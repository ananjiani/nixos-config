{
  pkgs,
  pkgs-stable,
  ...
}:
let
  # Wrapper for whisperx that sets LD_LIBRARY_PATH for PyTorch
  # uvx downloads pre-built wheels that need system libraries + CUDA
  # TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD: pyannote checkpoints use omegaconf objects
  whisperx-wrapper = pkgs.writeShellScriptBin "whisperx" ''
    export LD_LIBRARY_PATH=/run/opengl-driver/lib:/run/current-system/sw/share/nix-ld/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    export TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD=1
    exec ${pkgs.uv}/bin/uvx whisperx "$@"
  '';
in
{
  # Model conversion tools (HuggingFace -> GGUF)
  # WhisperX: use uvx with wrapper (nixpkgs broken: pyannote-audio 4.0)
  # See: https://github.com/NixOS/nixpkgs/issues/460172
  environment.systemPackages = with pkgs-stable; [
    llama-cpp # GGUF conversion and quantization
    (python3.withPackages (ps: [ ps.huggingface-hub ])) # Model downloads
    pkgs.uv # For ad-hoc Python tools
    whisperx-wrapper
  ];

  # Podman for container workloads
  virtualisation = {
    podman.enable = true;

    quadlet.containers = {
      # Wyoming Faster Whisper for voicemail transcription
      # Medium model holds ~3.7 GiB; manual-start to free RAM for Denethor.
      # Logs: journalctl -u wyoming-whisper.service
      wyoming-whisper = {
        autoStart = false;
        containerConfig = {
          image = "docker.io/rhasspy/wyoming-whisper:latest";
          publishPorts = [ "10300:10300" ];
          volumes = [ "/var/lib/wyoming-whisper:/data" ];
          podmanArgs = [ "--device=nvidia.com/gpu=all" ];
          exec = "--model medium --language en --uri tcp://0.0.0.0:10300 --data-dir /data --download-dir /data";
        };
      };
    };
  };

  # Data directory for whisper models
  systemd.tmpfiles.rules = [
    "d /var/lib/wyoming-whisper 0755 root root -"
  ];

  # Firewall - allow Wyoming protocol
  networking.firewall.allowedTCPPorts = [ 10300 ];
}

# Sync WoW's WTF folder with git. Replaces nix-warcraft's wow-wtf-sync, whose
# `rebase --autostash` exits 0 on a conflict and then uploads the conflict markers.
#
# Files are merged whole, in a side index, never in the live folder. The live files then
# change one at a time by rename, and the branch moves last. Killed at any point, the
# folder holds only complete files and the next run picks up from there.
#
#   wow-wtf-sync                 save, pull, push
#   wow-wtf-sync --keep-local    same, this machine's copy wins a conflict
#   wow-wtf-sync --keep-remote   same, the uploaded copy wins a conflict
#
# WTF_DIR, WTF_BRANCH and WTF_LOCAL_FILES (newline-separated git globs that never
# leave this machine) come from the Nix wrapper.

fail() {
  echo "wow-wtf-sync: $1" >&2
  notify-send --app-name="World of Warcraft" --urgency=critical "WoW settings sync stopped" "$1" 2>/dev/null || true
  exit 1
}

winner=""
case "${1:-}" in
  "") ;;
  --keep-local) winner=2 ;;
  --keep-remote) winner=3 ;;
  *)
    echo "Usage: wow-wtf-sync [--keep-local|--keep-remote]" >&2
    exit 2
    ;;
esac

if [ ! -d "$WTF_DIR/.git" ]; then
  # Never init here: the repo has to be cloned, or its history will not match.
  echo "wow-wtf-sync: $WTF_DIR is not a git clone yet; nothing to do"
  exit 0
fi
cd "$WTF_DIR"

exec 9>.git/wow-wtf-sync.lock
flock 9

playing() { pgrep -f '[Ww]ow\.exe' >/dev/null; }
if playing; then
  echo "wow-wtf-sync: WoW is running; skipped"
  exit 0
fi
if [ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] || [ "$(git symbolic-ref -q HEAD)" != "refs/heads/$WTF_BRANCH" ]; then
  fail "$WTF_DIR is in the middle of other git work. Finish that first."
fi

# Only this script's own git calls take these locks, for an instant. One this old was
# left by a kill, and would stop every later run.
find .git/HEAD.lock .git/refs -name '*.lock' -mmin +10 -delete 2>/dev/null || true
# File modes mean nothing to WoW; do not sync them.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fileMode GIT_CONFIG_VALUE_0=false

shared=(.)
while IFS= read -r glob; do
  [ -z "$glob" ] || shared+=(":(exclude,glob)$glob")
done <<<"${WTF_LOCAL_FILES:-}"

# Save what is here now. The machine's own files keep whatever git last had for them.
# cp -p: git spots same-second edits by comparing file times with the index's own.
index=.git/wow-index
rm -f "$index" "$index.lock"
[ ! -f .git/index ] || cp -p .git/index "$index"
GIT_INDEX_FILE=$index git read-tree --reset HEAD
GIT_INDEX_FILE=$index git add -A -- "${shared[@]}"
[ ! -d .addons ] || GIT_INDEX_FILE=$index git add -A -f -- .addons
here=$(git rev-parse HEAD)
tree=$(GIT_INDEX_FILE=$index git write-tree)
stamp="$(uname -n) at $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
if [ "$tree" != "$(git rev-parse 'HEAD^{tree}')" ]; then
  here=$(git commit-tree -p HEAD -m "WTF sync from $stamp" "$tree")
  git update-ref HEAD "$here"
fi
mv "$index" .git/index

git fetch -q origin "+refs/heads/$WTF_BRANCH:refs/remotes/origin/$WTF_BRANCH" ||
  fail "Could not reach the settings repo. Changes are saved here and go up next time."
there=$(git rev-parse "refs/remotes/origin/$WTF_BRANCH")
base=$(git merge-base "$here" "$there") || fail "This folder and the settings repo share no history."

if [ "$base" = "$there" ]; then
  merged=$here
elif [ "$base" = "$here" ]; then
  merged=$there
else
  export GIT_INDEX_FILE=.git/wow-merge-index
  rm -f "$GIT_INDEX_FILE" "$GIT_INDEX_FILE.lock"
  git read-tree -i -m --aggressive "$base" "$here" "$there"
  if [ -n "$(git ls-files -u)" ]; then
    [ -n "$winner" ] ||
      fail "Settings changed on both machines. Nothing was lost. Run wow-wtf-sync --keep-local or --keep-remote."
    git ls-files -u -z >.git/wow-conflicts
    # First clear every conflicted path, then put the winner back unless it deleted the file.
    while IFS= read -r -d "" entry; do
      git update-index --force-remove -- "${entry#*$'\t'}"
    done <.git/wow-conflicts
    while IFS= read -r -d "" entry; do
      read -r mode blob stage <<<"${entry%%$'\t'*}"
      [ "$stage" != "$winner" ] || git update-index --add --cacheinfo "$mode" "$blob" "${entry#*$'\t'}"
    done <.git/wow-conflicts
  fi
  merged=$(git commit-tree -p "$here" -p "$there" -m "WTF merge on $stamp" "$(git write-tree)")
  unset GIT_INDEX_FILE
fi

if [ "$merged" != "$there" ]; then
  git push -q origin "$merged:refs/heads/$WTF_BRANCH" || fail "Could not upload settings. They go up next time."
fi

# The launchers wait for this lock, so none opens while files change. The game may have
# started during a slow download, though: then its files win and the next run merges.
exec 8>.git/wow-write.lock
flock 8
git diff-tree -r -z --no-renames "$here" "$merged" -- "${shared[@]}" >.git/wow-changes
# Deletions first, so a folder that became a file is out of the way.
for pass in delete write; do
  while IFS= read -r -d "" meta && IFS= read -r -d "" file; do
    read -r _ _ old new _ <<<"$meta"
    if [ -z "${new//0/}" ]; then kind="delete"; else kind="write"; fi
    [ "$kind" = "$pass" ] || continue
    if playing; then
      echo "wow-wtf-sync: WoW started; the rest waits"
      exit 0
    fi
    [ ! -d "$file" ] || fail "$file is a folder here but a file in the settings repo."
    live=${old//[!0]/0}
    [ ! -e "$file" ] || live=$(git hash-object --no-filters -- "$file")
    [ "$live" != "$new" ] || continue
    [ "$live" = "$old" ] || fail "$file changed during the sync. Run wow-wtf-sync again."
    if [ "$kind" = delete ]; then
      rm -f -- "$file"
      rmdir -p --ignore-fail-on-non-empty -- "$(dirname -- "$file")" 2>/dev/null || true
    else
      mkdir -p -- "$(dirname -- "$file")"
      rm -f .git/wow-file
      git cat-file blob "$new" >.git/wow-file
      [ ! -e "$file" ] || chmod --reference="$file" .git/wow-file
      mv -fT -- .git/wow-file "$file"
    fi
  done <.git/wow-changes
done

git update-ref HEAD "$merged" "$here"
# Through the side index again: a killed git would leave .git/index.lock behind for good.
rm -f "$index" "$index.lock"
cp -p .git/index "$index"
GIT_INDEX_FILE=$index git read-tree --reset HEAD
mv "$index" .git/index
echo "wow-wtf-sync: done"

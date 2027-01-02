# Two machines, one remote: run with the sync script's path as $1.
set -euo pipefail
sync=$1
export HOME=$PWD GIT_CONFIG_GLOBAL=/dev/null WTF_BRANCH=main
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
pc() { WTF_DIR=$PWD/pc WTF_LOCAL_FILES="" bash -euo pipefail "$sync" "$@"; }
deck() { WTF_DIR=$PWD/deck WTF_LOCAL_FILES=$'Account/*/keys\nAccount/**/AddOns.txt' bash -euo pipefail "$sync" "$@"; }
is() { [ "$(cat "$1")" = "$2" ] || { echo "FAIL line ${BASH_LINENO[0]}: $1 is '$(cat "$1")', want '$2'"; exit 1; }; }

git init -q --bare -b main remote
git clone -q remote pc 2>/dev/null
git -C pc checkout -qb main
mkdir -p "pc/Account/1#1/A B"
echo base >"pc/Account/1#1/a.lua"
echo base >"pc/Account/1#1/b.lua"
echo pc >"pc/Account/1#1/keys"
echo pc >"pc/Account/1#1/A B/AddOns.txt"
git -C pc add -A
git -C pc commit -qm base
git -C pc push -q origin main
git clone -q remote deck
p="pc/Account/1#1" d="deck/Account/1#1"

# Changes flow both ways; the Deck's own files stay put on both sides.
echo deck >"$d/a.lua"; echo deck >"$d/keys"; echo deck >"$d/A B/AddOns.txt"
mkdir "$d/New"; echo deck >"$d/New/AddOns.txt"; echo deck >"$d/New/x.lua"
deck; pc
is "$p/a.lua" deck; is "$p/keys" pc; is "$p/A B/AddOns.txt" pc; is "$p/New/x.lua" deck
[ ! -e "$p/New/AddOns.txt" ]
is "$d/keys" deck; is "$d/A B/AddOns.txt" deck; is "$d/New/AddOns.txt" deck
echo pc2 >"$p/keys"; echo pc2 >"$p/b.lua"; echo pc2 >"$p/New/AddOns.txt"
pc; deck
is "$d/b.lua" pc2; is "$d/keys" deck; is "$d/New/AddOns.txt" deck; is "$p/keys" pc2

# Same file on both machines: stop, keep each side whole, upload nothing.
printf 'l1\nl2\nl3\nl4\nl5\nl6\nl7\n' >"$p/a.lua"; pc; deck
sed -i s/l1/deck/ "$d/a.lua"; deck
sed -i s/l7/pc/ "$p/a.lua"; before=$(cat "$p/a.lua")
if pc; then echo "FAIL: conflict not reported"; exit 1; fi
is "$p/a.lua" "$before"
if git -C remote grep -q '<<<<<<<' main; then echo "FAIL: markers uploaded"; exit 1; fi
[ -z "$(git -C pc status --porcelain)" ]
if pc; then echo "FAIL: second conflict not reported"; exit 1; fi
pc --keep-local; deck
is "$p/a.lua" "$before"; is "$d/a.lua" "$before"

echo one >"$p/a.lua"; pc
echo two >"$d/a.lua"; echo mine >"$d/keys"
if deck; then echo "FAIL: deck conflict not reported"; exit 1; fi
is "$d/a.lua" two; is "$d/keys" mine
deck --keep-remote
is "$d/a.lua" one; is "$d/keys" mine

# Offline: fail, keep everything, catch up later.
mv remote gone; echo off >"$d/b.lua"
if deck; then echo "FAIL: offline not reported"; exit 1; fi
is "$d/b.lua" off; is "$d/keys" mine
mv gone remote; deck; pc; is "$p/b.lua" off

# One side deletes, the other edits: both answers work, whoever deleted.
for keep in local remote; do
  echo x >"$p/del.lua"; pc; deck
  rm "$p/del.lua"; pc
  echo edit >"$d/del.lua"
  if deck; then echo "FAIL: delete/edit not reported"; exit 1; fi
  is "$d/del.lua" edit
  deck --keep-$keep; pc
  if [ $keep = local ]; then is "$p/del.lua" edit; else [ ! -e "$d/del.lua" ]; fi
done

# The Deck deleting one of its own files is the Deck's business.
rm "$d/keys"; echo pc3 >"$p/keys"; pc; deck; pc
[ ! -e "$d/keys" ]; is "$p/keys" pc3
echo mine >"$d/keys"

# Killed at any git or mv call: whole files only, own files untouched, next run finishes.
mkdir bin
for tool in git mv; do
  real=$(command -v $tool)
  cat >bin/$tool <<SH
#!$BASH
n=\$((\$(cat "\$COUNT") + 1)); echo \$n >"\$COUNT"
[ \$n != "\$KILL_AT" ] || kill -9 \$PPID
exec $real "\$@"
SH
  chmod +x bin/$tool
done
kills=0
for at in $(seq 1 60); do
  for f in 1 2 3; do echo "pc $at $f" >"$p/k$f.lua"; done
  pc; echo "deck $at" >"$d/own.lua"; echo "keys $at" >"$d/keys"
  echo 0 >count
  if COUNT=$PWD/count KILL_AT=$at PATH=$PWD/bin:$PATH deck; then break; fi
  kills=$((kills + 1))
  for f in 1 2 3; do case "$(cat "$d/k$f.lua" 2>/dev/null)" in "" | "pc $at $f" | "pc $((at - 1)) $f") ;; *) echo "FAIL: torn k$f"; exit 1 ;; esac; done
  is "$d/keys" "keys $at"
  # The game saves before anything recovers.
  echo "played $at" >"$d/own.lua"; echo "new keys $at" >"$d/keys"
  deck; pc
  is "$d/own.lua" "played $at"; is "$p/own.lua" "played $at"; is "$d/keys" "new keys $at"
  for f in 1 2 3; do is "$d/k$f.lua" "pc $at $f"; done
done
[ $kills -gt 15 ] && [ $kills -lt 60 ] || { echo "FAIL: $kills kill points"; exit 1; }
echo "survived $kills kill points"

# A killed git leaves ref locks; old ones do not stop the next run.
touch -d '1 hour ago' deck/.git/HEAD.lock deck/.git/refs/heads/main.lock
echo locks >"$d/own.lua"; deck; pc; is "$p/own.lua" locks

# Private files stay private, and mode changes do not travel.
echo one >"$d/b.lua"; deck; pc
chmod 600 "$p/b.lua"; echo two >"$d/b.lua"; chmod +x "$d/b.lua"; deck; pc
is "$p/b.lua" two; [ "$(stat -c %a "$p/b.lua")" = 600 ]

# A folder that became a file, and a folder in the way.
mkdir "$p/df"; echo x >"$p/df/x.lua"; pc; deck
rm -r "$p/df"; echo flat >"$p/df"; pc; deck; is "$d/df" flat
echo way >"$p/way"; pc; mkdir "$d/way"
if deck; then echo "FAIL: folder in the way not reported"; exit 1; fi
[ -z "$(ls -A "$d/way")" ]; rmdir "$d/way"; deck; is "$d/way" way

# The launchers' lock holds back live changes.
echo locked >"$p/b.lua"; pc
(flock 8; touch held; sleep 2; cat "$d/b.lua" >seen) 8>deck/.git/wow-write.lock &
until [ -e held ]; do sleep 0.1; done
deck; wait; is seen two; is "$d/b.lua" locked

# .addons is ignored by the repo's .gitignore but still shared.
printf '/*\n!/Account\n' >pc/.gitignore; git -C pc add -f .gitignore; pc; deck
mkdir -p deck/.addons; echo list >deck/.addons/deck.json; deck; pc
is pc/.addons/deck.json list

mkdir plain; WTF_DIR=$PWD/plain bash -euo pipefail "$sync"; [ ! -e plain/.git ]
echo "wow-wtf-sync: all tests passed"

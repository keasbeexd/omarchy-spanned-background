#!/usr/bin/bash
# Regression tests for bin/check-bg, the gate every wallpaper path passes before
# Qt's image loader sees it. Run from anywhere: tests/check-bg.sh
#
# Every case runs under a deadline, so a helper that opened a FIFO would fail
# the test by timing out instead of hanging it. HOME is a temporary directory,
# so the snapshots land there.

set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
helper="$here/bin/check-bg"
qml="$here/SpannedBackground.qml"

dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
home="$dir/home"
mkdir -m 700 "$home"
stills="$home/.cache/keasbeexd.spanned-background/stills"

fail=0
run() { /usr/bin/timeout -k 1 5 env -i HOME="$home" PATH=/usr/bin "$helper" "$@"; }
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }

# Field n (1-3) of the helper's output for these arguments.
field() { local n=$1; shift; run "$@" | /usr/bin/awk -F'\t' -v n="$n" '{ printf "%s", $n }'; }

# The local path a file:// URL from the helper names.
local_path() {
  python3 -I -c 'import sys, urllib.parse as u; s = sys.argv[1]; assert s.startswith("file://"); print(u.unquote(s[7:]), end="")' "$1"
}

expect() {
  local name=$1 want=$2; shift 2
  local got rc
  got=$(run "$@"); rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "$name: exit $rc"
  elif [ "$got" != "$want" ]; then
    bad "$name: got [$got] want [$want]"
  else
    ok "$name"
  fi
}

# A still comes back as a snapshot in the private cache holding the same bytes.
is_snapshot_of() {
  local name=$1 url=$2 src=$3 p
  p=$(local_path "$url" 2>/dev/null) || { bad "$name: not a file URL: [$url]"; return; }
  case "$p" in
    "$stills"/*) ;;
    *) bad "$name: [$p] is not in the snapshot directory"; return ;;
  esac
  if [ -L "$p" ] || [ ! -f "$p" ]; then bad "$name: snapshot is not a regular file"; return; fi
  if ! cmp -s -- "$p" "$src"; then bad "$name: snapshot differs from the source"; return; fi
  if [ "$(stat -c %a -- "$p")" != 600 ]; then bad "$name: snapshot mode $(stat -c %a -- "$p")"; return; fi
  ok "$name"
}

head -c 4096 /dev/urandom >"$dir/wall.jpg"
head -c 2048 /dev/urandom >"$dir/other.png"
mkfifo "$dir/fifo.jpg"
mkdir "$dir/dir.jpg"
ln -s "$dir/wall.jpg" "$dir/link.jpg"
ln -s "$dir/fifo.jpg" "$dir/fifolink.jpg"
python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$dir/sock.jpg"
printf 'v' >"$dir/clip.mp4"
canon_clip=$(readlink -f -- "$dir/clip.mp4")

# --- accepted ---------------------------------------------------------------
url=$(field 4 "" "$dir/wall.jpg" "")
is_snapshot_of "regular file becomes a snapshot" "$url" "$dir/wall.jpg"
[ "$(stat -c %a -- "$stills")" = 700 ] && ok "snapshot directory is mode 700" || bad "snapshot directory mode"
[ "$(field 4 "" "$dir/wall.jpg" "")" = "$url" ] && ok "same file reuses its snapshot" || bad "same file got a new snapshot"
[ "$(field 4 "" "file://$dir/wall.jpg" "")" = "$url" ] && ok "file:// URL accepted" || bad "file:// URL"
[ "$(field 4 "" "$dir/link.jpg" "")" = "$url" ] && ok "symlink resolved to its target" || bad "symlink"
canon=$(readlink -f -- "$dir/wall.jpg")
canon_other=$(readlink -f -- "$dir/other.png")
[ "$(field 3 "" "$dir/link.jpg" "")" = "$canon" ] && ok "canonical path comes back beside the URL" || bad "canonical path"
out=$(run "$dir/other.png" "$dir/wall.jpg" "$dir/other.png")
IFS=$'\t' read -r p1 u1 p2 u2 p3 u3 <<<"$out"
is_snapshot_of "from becomes a snapshot" "$u1" "$dir/other.png"
[ "$p1" = "$canon_other" ] && [ "$p2" = "$canon" ] && [ "$u2" = "$url" ] && [ "$p3" = "$p1" ] && [ "$u3" = "$u1" ] \
  && ok "six fields in order" || bad "six fields: [$out]"
# A video gets a private name too: a hard link to the checked inode here,
# a copy when the source is on another filesystem.
clip_url=$(field 4 "" "$dir/clip.mp4" "")
clip_path=$(local_path "$clip_url" 2>/dev/null)
case "$clip_path" in
  "$stills"/*.mp4)
    [ "$(stat -c %d:%i -- "$clip_path")" = "$(stat -c %d:%i -- "$dir/clip.mp4")" ] \
      && ok "video gets a hard link to the checked inode" || bad "video link is a different inode" ;;
  *) bad "video URL is not a private name: [$clip_url]" ;;
esac
[ "$(field 3 "" "$dir/clip.mp4" "")" = "$canon_clip" ] && ok "video canonical path comes back" || bad "video canonical path"
rm -- "$dir/clip.mp4"; mkfifo "$dir/clip.mp4"
[ -f "$clip_path" ] && [ ! -p "$clip_path" ] && ok "video path swapped for a FIFO: private name unaffected" || bad "video swap reaches the private name"
if [ -d /dev/shm ] && [ -w /dev/shm ]; then
  shm=$(mktemp -d /dev/shm/check-bg.XXXXXX)
  head -c 1024 /dev/urandom >"$shm/far.webm"
  far_url=$(field 4 "" "$shm/far.webm" "")
  far_path=$(local_path "$far_url" 2>/dev/null)
  if [ -f "$far_path" ] && cmp -s -- "$far_path" "$shm/far.webm" \
     && [ "$(stat -c %i -- "$far_path")" != "$(stat -c %i -- "$shm/far.webm")" ]; then
    ok "video on another filesystem is copied"
  else
    bad "video on another filesystem: [$far_url]"
  fi
  rm -rf -- "$shm"
fi

# --- the gap this helper closes -----------------------------------------------
# Once the helper has answered, replacing the original with a FIFO must not
# change what the returned URL names.
cp -- "$dir/wall.jpg" "$dir/swap.jpg"
swap_url=$(field 4 "" "$dir/swap.jpg" "")
rm -- "$dir/swap.jpg"
mkfifo "$dir/swap.jpg"
swap_path=$(local_path "$swap_url")
if [ -f "$swap_path" ] && [ ! -p "$swap_path" ] && cmp -s -- "$swap_path" "$dir/wall.jpg"; then
  ok "path swapped for a FIFO after the check: URL still names the checked bytes"
else
  bad "path swap after the check reaches the returned URL"
fi
case "$swap_path" in
  "$dir/swap.jpg") bad "returned URL is the caller's path" ;;
  *) ok "returned URL is never the caller's path" ;;
esac

# Something planted at a snapshot's name is replaced, not used.
plant=$(local_path "$url")
rm -- "$plant"
mkfifo "$plant"
again=$(field 4 "" "$dir/wall.jpg" "")
[ "$again" = "$url" ] && [ -f "$plant" ] && [ ! -p "$plant" ] && cmp -s -- "$plant" "$dir/wall.jpg" \
  && ok "FIFO planted at a snapshot name is replaced" || bad "planted FIFO at snapshot name"

# --- refused ------------------------------------------------------------------
expect "FIFO refused"                   "" "" "$dir/fifo.jpg" "$dir/fifo.jpg"
expect "symlink to FIFO refused"        "" "" "$dir/fifolink.jpg" ""
expect "socket refused"                 "" "" "$dir/sock.jpg" ""
expect "character device refused"       "" "" "/dev/null" ""
expect "directory refused"              "" "" "$dir/dir.jpg" ""
expect "missing file refused"           "" "" "$dir/none.jpg" ""
expect "relative path refused"          "" "" "wall.jpg" ""
expect "http URL refused"               "" "" "http://127.0.0.1/wall.jpg" ""
expect "control character refused"      "" "" "$dir/wall.jpg
" ""
expect "refused from and final dropped" "		$canon	$url		" "$dir/fifo.jpg" "$dir/wall.jpg" "/dev/zero"
expect "wrong argument count refused"   "" "$dir/wall.jpg"

# A symlink where the snapshot directory should be is not followed.
home2="$dir/home2"
mkdir -p "$home2/.cache" "$dir/elsewhere"
ln -s "$dir/elsewhere" "$home2/.cache/keasbeexd.spanned-background"
got=$(/usr/bin/timeout -k 1 5 env -i HOME="$home2" PATH=/usr/bin "$helper" "" "$dir/wall.jpg" "")
if [ -z "$got" ] && [ -z "$(ls -A "$dir/elsewhere")" ]; then
  ok "symlinked snapshot directory refused"
else
  bad "symlinked snapshot directory followed: [$got]"
fi

# --- pruning ------------------------------------------------------------------
for i in $(seq 1 12); do
  printf '%s' "$i" >"$dir/p$i.jpg"
  touch -d "@$((1700000000 + i))" "$dir/p$i.jpg"
  run "" "$dir/p$i.jpg" "" >/dev/null
done
count=$(find "$stills" -type f ! -name '*.mp4' ! -name '*.webm' | wc -l)
videos=$(find "$stills" -type f \( -name '*.mp4' -o -name '*.webm' \) | wc -l)
[ "$count" -le 8 ] && ok "old still snapshots pruned ($count kept)" || bad "stills not pruned: $count"
[ "$videos" -le 2 ] && ok "video names capped ($videos kept)" || bad "videos not pruned: $videos"

# --- the shell ----------------------------------------------------------------
# No IPC method may assign a path without going through requestBackground.
ipc=$(/usr/bin/awk '/IpcHandler \{/,/^  \}$/' "$qml")
if printf '%s' "$ipc" | grep -Eq 'root\.(applyBackground|transitionBackgroundWithTheme)\('; then
  bad 'IPC handler assigns a path without bin/check-bg'
else
  ok 'IPC handler routes every path through bin/check-bg'
fi
# Only the checked result reaches the assignment, and it is not rewritten.
callers=$(grep -nE '(^|[^.a-zA-Z])applyBackground\(' "$qml" | grep -v 'function applyBackground' | wc -l)
[ "$callers" -eq 2 ] && ok 'applyBackground has only the two checked callers' || bad "applyBackground callers: $callers"
# Omarchy's shell calls setBackground on the service directly; it must exist
# and go through the check.
if /usr/bin/awk '/function setBackground/,/^  \}$/' "$qml" | grep -q 'requestBackground('; then
  ok 'setBackground exists and goes through bin/check-bg'
else
  bad 'setBackground missing or unchecked'
fi
# The media player gets private names only, never a path.
if /usr/bin/awk '/function mediaUrl/,/^  \}$/' "$qml" | grep -q 'fileUrl'; then
  bad 'mediaUrl turns a path into a URL'
else
  ok 'mediaUrl only returns checked private names'
fi
# The image loader gets snapshot URLs only, never a path.
if /usr/bin/awk '/function imageUrl/,/^  \}$/' "$qml" | grep -q 'fileUrl'; then
  bad 'imageUrl turns a path into a URL'
else
  ok 'imageUrl only returns checked snapshot URLs'
fi
if /usr/bin/awk '/function applyCheckedBackground/,/^  \}$/' "$qml" | grep -q normalisePath; then
  bad 'checked URLs are normalised again'
else
  ok 'checked URLs are used verbatim'
fi
if grep -nE '(^|[^.a-zA-Z])transitionBackground\(' "$qml" >/dev/null; then
  bad 'an unchecked setter still exists'
else
  ok 'no unchecked setter left'
fi

exit "$fail"

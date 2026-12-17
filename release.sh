#!/usr/bin/env bash
# Cut a console release -- check the build, tag, push, GitHub Release.
# Modelled on B960-firmware/release.sh.  Prompts for everything it needs; the
# version is set by hand in version.txt.in and only read here.
#
#   ./release.sh                 # prompt for everything
#   ./release.sh --product B360  # skip the product prompt
#   ./release.sh --dry-run       # print the git/gh commands instead of running them
#
# Safe to abort at any prompt: nothing is pushed until you say so.
set -euo pipefail

DRY=0
PRODUCT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)   DRY=1 ;;
    --product)   PRODUCT="${2:?--product needs a value}"; shift ;;
    --product=*) PRODUCT="${1#*=}" ;;
    -h|--help)   sed -n '2,9p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "unknown option: $1  (try --help)" >&2; exit 1 ;;
  esac
  shift
done

# --- little helpers ---------------------------------------------------------
ask() {  # ask VAR "question" "default"
  local answer
  read -r -p "$2 [$3]: " answer
  printf -v "$1" '%s' "${answer:-$3}"
}
confirm() { local answer; read -r -p "$1 [y/N] " answer; [ "$answer" = y ] || [ "$answer" = Y ]; }
die()     { echo "release.sh: $*" >&2; exit 1; }
warn()    { echo "release.sh: WARNING -- $*" >&2; }
run()     { if [ "$DRY" = 1 ]; then echo "DRY RUN: $*"; else "$@"; fi; }

cd "$(git rev-parse --show-toplevel)" || die "not in a git repository"
if [ "$DRY" = 1 ]; then echo "*** DRY RUN -- no tag, no push, no release ***"; fi

# --- 1. preconditions -------------------------------------------------------
branch=$(git rev-parse --abbrev-ref HEAD)
[ "$branch" = main ] || confirm "On branch '$branch', not main. Continue?" \
  || die "aborted"
if [ -n "$(git status --porcelain)" ]; then
  git status --short
  die "working tree is dirty -- commit or stash first, so the tag matches what you built"
fi

# --- 2. product -------------------------------------------------------------
if [ -z "$PRODUCT" ]; then
  echo
  echo "Product profiles in products/:"
  for prof in products/*.json; do
    name=$(basename "$prof" .json)
    [ "$name" = TEMPLATE ] || echo "  ${name^^}"
  done
  ask PRODUCT "Product this release ships as" "B360"
fi

# Exe name and title come from product.py, the same derivation the build uses.
derived=$(python3 - "$PRODUCT" <<'EOF'
import sys
sys.path.insert(0, ".")
import product
prof = product.load(sys.argv[1])
print(prof.exe)
print(prof.title)
EOF
) || die "unknown PRODUCT '$PRODUCT' -- add products/<name>.json (copy TEMPLATE.json)"
EXE=$(sed -n 1p <<<"$derived")
TITLE=$(sed -n 2p <<<"$derived")
EXE_PATH="dist/$EXE.exe"
APPIMAGE="dist/$EXE.AppImage"

# --- 3. version ---------------------------------------------------------------
# version.txt.in holds the release version (e.g. A1) in the two strings and the
# numeric R-N.Q as filevers/prodvers (R, N, Q, 0); each pair must agree.
VFILE=version.txt.in
tuple_ver()  { grep -oP "^\s*$1=\(\K[0-9, ]+" "$VFILE" | tr -d ' ' | tr , .; }
string_ver() { grep -oP "StringStruct\('$1', '\K[^']+" "$VFILE"; }
FILEVERS=$(tuple_ver filevers || true)
PRODVERS=$(tuple_ver prodvers || true)
VERSION=$(string_ver FileVersion || true)
PRODVER_STR=$(string_ver ProductVersion || true)
if [ -z "$VERSION" ] || [ "$PRODVER_STR" != "$VERSION" ]; then
  die "$VFILE: FileVersion=$VERSION ProductVersion=$PRODVER_STR -- set both strings"
fi
if [ -z "$FILEVERS" ] || [ "$PRODVERS" != "$FILEVERS" ]; then
  die "$VFILE: filevers=$FILEVERS prodvers=$PRODVERS -- set both"
fi
IFS=. read -r var_rel feat_inc bug_fix _ <<<"$FILEVERS"
NUMVER="$var_rel-$feat_inc.$bug_fix"           #< R-N.Q
TAG="$EXE-$VERSION"

echo
printf '  %-11s %-22s %s\n' \
  Product    "$PRODUCT"   "products/$(tr '[:upper:]' '[:lower:]' <<<"$PRODUCT").json" \
  Title      "$TITLE"     "" \
  Executable "$EXE.exe"   dist/ \
  AppImage   "$EXE.AppImage" dist/ \
  Version    "$VERSION"   "$VFILE   FileVersion/ProductVersion" \
  R-N.Q      "$NUMVER"    "$VFILE   filevers/prodvers ($FILEVERS)" \
  Tag        "$TAG"       "exe name + version"
echo
confirm "Do the product, the exe name and the versions agree?" \
  || die "roll them first, then re-run"

# --- 4. build ---------------------------------------------------------------
# The exe is a Windows build. From WSL, cmd.exe runs the .bat on the \\wsl.localhost
# path (it pushd's to its own folder); otherwise build on Windows and re-run.
if command -v cmd.exe >/dev/null && command -v wslpath >/dev/null \
   && confirm "Run 'build_console_exe.bat $PRODUCT' through Windows now?"; then
  bat=$(wslpath -w "$PWD/build_console_exe.bat")
  ( cd /mnt/c && cmd.exe /c "$bat" "$PRODUCT" ) || die "build failed"
fi

# Inputs to both builds; each artifact adds its own build script and extras.
BUILD_INPUTS=(b360_console_app.py b360_link.py b360_capture.py product.py
              b360_console.html b360_wave_viewer.html console.ico
              products tools/gen_build_files.py)

check_artifact() {  # check_artifact PATH BUILD_SCRIPT [EXTRA_INPUT...] -- present, hash matches, not stale
  local path=$1 script=$2 newer
  shift 2
  [ -f "$path" ] || die "$path not found -- build it: $script $PRODUCT"
  [ -f "$path.sha256" ] || die "$path.sha256 not found -- the build writes it; rebuild"
  [ "$(cut -d' ' -f1 "$path.sha256")" = "$(sha256sum "$path" | cut -d' ' -f1)" ] \
    || die "$path.sha256 does not match $path -- rebuild"
  # Stale build: a build input in the (clean) tree is newer than the artifact.
  newer=$(find "${BUILD_INPUTS[@]}" "$script" "$@" -type f -newer "$path" 2>/dev/null || true)
  if [ -n "$newer" ]; then
    sed 's/^/  /' <<<"$newer"
    confirm "The files above changed after $path was built. Stale build? Continue?" \
      || die "aborted"
  fi
}

check_artifact "$EXE_PATH" build_console_exe.bat "$VFILE"   #< only the exe embeds the version
check_artifact "$APPIMAGE" ./build_console_appimage.sh
HASH=$(sha256sum "$EXE_PATH" | cut -d' ' -f1)
APPIMAGE_HASH=$(sha256sum "$APPIMAGE" | cut -d' ' -f1)

# What the exe says it is, from its version resource. -n 1: strings skips
# anything under 4 chars by default, which would hide a version like A1.
if command -v strings >/dev/null; then
  emb_ver=$(strings -el -n 1 "$EXE_PATH" | grep -m1 -A1 -x FileVersion | tail -1 || true)
  emb_name=$(strings -el -n 1 "$EXE_PATH" | grep -m1 -A1 -x OriginalFilename | tail -1 || true)
  if [ "$emb_ver" != "$VERSION" ] || [ "$emb_name" != "$EXE.exe" ]; then
    confirm "$EXE_PATH says it is $emb_name $emb_ver, expected $EXE.exe $VERSION. Stale build? Continue?" \
      || die "aborted"
  fi
else
  warn "strings is not installed -- the exe's embedded version was not checked"
fi

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  die "tag $TAG already exists -- roll the version in $VFILE (both strings, and filevers/prodvers)"
fi

# --- 5. tag message ---------------------------------------------------------
echo
echo "Tag message details:"
ask CHECKLIST "Checklist file (blank if none is signed off)" ""
ask SIGNER    "Released by" "$(git config user.name)"
ask SIGNDATE  "Date" "$(date +%F)"
ask ISSUES    "Known issues" "none"

msg=$(mktemp)
cat > "$msg" <<EOF
$PRODUCT release $TAG

Version:    $VERSION (file version $NUMVER)
Built as:   build_console_exe.bat $PRODUCT, ./build_console_appimage.sh $PRODUCT
Executable: $EXE.exe
SHA-256:    $HASH
AppImage:   $EXE.AppImage
SHA-256:    $APPIMAGE_HASH
EOF
# Only claim a checklist sign-off when there actually is one.
if [ -n "$CHECKLIST" ]; then
  echo "Checklist: $CHECKLIST, signed $SIGNER $SIGNDATE" >> "$msg"
else
  echo "Released by: $SIGNER $SIGNDATE" >> "$msg"
fi
echo "Known issues: $ISSUES" >> "$msg"

echo
echo "--- git tag -a $TAG -----------------------------------------"
cat "$msg"
echo "-------------------------------------------------------------"
confirm "Create this tag?" || { rm -f "$msg"; die "aborted"; }
run git tag -a "$TAG" -F "$msg"
rm -f "$msg"

confirm "Push tag $TAG to origin?" || { echo "Tag is local only. Push later with: git push origin $TAG"; exit 0; }
run git push origin "$TAG"

# --- 6. source archive ------------------------------------------------------
# make_src_archive.sh decides what goes in (and leaves out dist/ and the plan).
EXTRA_ASSETS=()
if confirm "Build the source archive for $TAG?"; then
  command -v unzip >/dev/null || die "unzip is not installed (make_src_archive.sh lists the zip with it)"
  src_rev="$TAG"
  if [ "$DRY" = 1 ]; then src_rev=HEAD; fi       #< no tag exists in a dry run
  src_zip=$(./make_src_archive.sh "$src_rev" | tee /dev/stderr | grep -oP '^Wrote \K\S+')
  [ -f "$src_zip" ] || die "make_src_archive.sh did not report its output file"
  EXTRA_ASSETS+=("$src_zip")
fi

# --- 7. GitHub Release ------------------------------------------------------
echo
confirm "Create the GitHub Release for $TAG?" || { echo "Done (tag only)."; exit 0; }
ASSETS=("$EXE_PATH" "$EXE_PATH.sha256" "$APPIMAGE" "$APPIMAGE.sha256" "${EXTRA_ASSETS[@]}")
command -v gh >/dev/null || die "gh not installed -- release assets: ${ASSETS[*]}"

ask NOTES "Release notes file (blank = use the tag message)" ""
notes_arg=()
if [ -n "$NOTES" ] && [ -f "$NOTES" ]; then
  notes_arg=(--notes-file "$NOTES")
else
  if [ -n "$NOTES" ]; then echo "No such file '$NOTES' -- using the tag message as the release body."; fi
  notes_arg=(--notes "$(git tag -l --format='%(contents)' "$TAG")")
fi
pre_arg=()
if confirm "Mark as pre-release?"; then pre_arg=(--prerelease); fi

run gh release create "$TAG" "${ASSETS[@]}" \
  --title "$TITLE $VERSION" "${notes_arg[@]}" "${pre_arg[@]}"

echo "Done: $TAG"

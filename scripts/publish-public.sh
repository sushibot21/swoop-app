#!/bin/bash
# Publish a new public version of Swoop in one go, from the private development checkout:
#
#   scripts/publish-public.sh 0.2.0 "What changed, one line or a few"
#   scripts/publish-public.sh 0.2.0 --notes-file notes.md
#   scripts/publish-public.sh --dry-run          # everything except changing any repository: build, copy, scan, show
#   scripts/publish-public.sh --files-only "README images"   # files only: no version, no DMG, no release
#
# 1. Checks: a clean private checkout, a public copy with a fresh history, a no-reply commit identity, a newer version.
# 2. Sets the version in Resources/Info.plist, commits and pushes that in the private repository.
# 3. Builds the DMG (scripts/make-dmg.sh: refuses if this Mac's home path is inside the app).
# 4. Copies the current files (no history) into the public copy and scans them, and the app, for private words:
#    this Mac's home path and user name, the private repository's commit emails, key-like strings, and every pattern in
#    the local word list (PUBLISH_BLOCKLIST, one extended regex per line, kept outside both repositories). Any hit stops.
# 5. Commits and pushes the public copy, then creates the GitHub release with the DMG.
#
# Settings (environment): PUBLIC_DIR (default ~/swoop-public), PUBLIC_REPO (default sushibot21/swoop-app),
# PUBLISH_BLOCKLIST (default ~/.config/swoop/publish-blocklist).
set -euo pipefail
cd "$(dirname "$0")/.."
PRIVATE="$PWD"
PUBLIC_DIR="${PUBLIC_DIR:-$HOME/swoop-public}"
PUBLIC_REPO="${PUBLIC_REPO:-sushibot21/swoop-app}"
BLOCKLIST="${PUBLISH_BLOCKLIST:-$HOME/.config/swoop/publish-blocklist}"
PLIST=Resources/Info.plist

DRY=0; FILES=0; VERSION=""; NOTES=""; NOTES_FILE=""
COMMIT_TRAILER="${COMMIT_TRAILER:-}"   # optional last lines for both commits, for example a Co-Authored-By line
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --files-only) FILES=1 ;;   # docs and source only: no version, no DMG, no release (the argument is the commit message)
    --notes-file) shift; NOTES_FILE="$1" ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) if [ -z "$VERSION" ]; then VERSION="$1"; else NOTES="$1"; fi ;;
  esac
  shift
done

say() { printf '\n== %s\n' "$*"; }
die() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }
CURRENT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
if [ "$FILES" = 1 ]; then NOTES="${VERSION:-Update files}"; VERSION="$CURRENT"; fi
[ -z "$VERSION" ] && { [ "$DRY" = 1 ] && VERSION="$CURRENT" || die "give the new version, for example: scripts/publish-public.sh 0.2.0 \"notes\""; }
[ -n "$NOTES_FILE" ] && NOTES=$(cat "$NOTES_FILE")

say "Checks"
command -v gh >/dev/null || die "the GitHub CLI (gh) is not installed"
[ -f "$BLOCKLIST" ] || die "no private word list at $BLOCKLIST (one extended regex per line: your name, email, employer, people, clients)"
git diff --quiet HEAD && [ -z "$(git status --porcelain --untracked-files=no)" ] || die "the private checkout has uncommitted changes"
case "$(git remote get-url origin)" in *"$PUBLIC_REPO"*) die "run this from the private checkout, not the public one" ;; esac
[ -d "$PUBLIC_DIR/.git" ] || die "no public copy at $PUBLIC_DIR (clone $PUBLIC_REPO there)"
case "$(git -C "$PUBLIC_DIR" remote get-url origin)" in *"$PUBLIC_REPO"*) ;; *) die "$PUBLIC_DIR is not a clone of $PUBLIC_REPO" ;; esac
PUB_EMAIL=$(git -C "$PUBLIC_DIR" config user.email || true)
case "$PUB_EMAIL" in *users.noreply.github.com) ;; *) die "set a GitHub no-reply commit email in $PUBLIC_DIR (git config user.email ...)" ;; esac
if [ "$DRY" = 0 ] && [ "$FILES" = 0 ]; then
  [ "$(printf '%s\n%s\n' "$CURRENT" "$VERSION" | sort -V | tail -1)" = "$VERSION" ] && [ "$VERSION" != "$CURRENT" ] \
    || die "$VERSION is not newer than $CURRENT"
  gh release view "v$VERSION" -R "$PUBLIC_REPO" >/dev/null 2>&1 && die "v$VERSION is already released"
fi
echo "version $CURRENT -> $VERSION, public copy $PUBLIC_DIR ($PUBLIC_REPO), word list $(grep -cv '^\s*$' "$BLOCKLIST") patterns"

if [ "$DRY" = 0 ] && [ "$FILES" = 0 ] && [ "$VERSION" != "$CURRENT" ]; then
  say "Version $VERSION in the private repository"
  BUILDNO=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $((BUILDNO + 1))" "$PLIST"
  MSG="Swoop $VERSION"; [ -n "$COMMIT_TRAILER" ] && MSG="$MSG"$'\n\n'"$COMMIT_TRAILER"
  git commit -q -m "$MSG" "$PLIST"
  git push -q origin HEAD
fi

DMG="build/Swoop-$VERSION.dmg"
if [ "$FILES" = 0 ]; then
  say "Building the DMG"
  scripts/make-dmg.sh
  [ -f "$DMG" ] || die "no $DMG"
fi

say "Copying the current files into the public copy"
STAGE=$(mktemp -d)
git archive HEAD | tar -x -C "$STAGE"
if [ "$DRY" = 1 ]; then TARGET=$(mktemp -d); cp -R "$PUBLIC_DIR/.git" "$TARGET/.git"; else TARGET="$PUBLIC_DIR"; fi
# Replace everything but .git, so files deleted here are deleted there too.
find "$TARGET" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -R "$STAGE"/. "$TARGET"/
rm -rf "$STAGE"

say "Scanning for private words"
PATTERNS=$(mktemp)
grep -v '^\s*$' "$BLOCKLIST" > "$PATTERNS"
printf '%s\n' "$HOME" "/Users/$(whoami)" >> "$PATTERNS"
git log --format='%ae%n%ce' | sort -u | grep -v 'users.noreply.github.com' | grep -v 'noreply@anthropic.com' | sed 's/[.[\*^$()+?{}|]/\\&/g' >> "$PATTERNS" || true
printf '%s\n' 'gsk_[A-Za-z0-9]{12,}' 'nvapi-[A-Za-z0-9_-]{12,}' 'sk-ant-[A-Za-z0-9_-]{12,}' 'gh[pousr]_[A-Za-z0-9]{20,}' >> "$PATTERNS"
HITS=$( (grep -rniE -f "$PATTERNS" --exclude-dir=.git "$TARGET" || true; [ "$FILES" = 0 ] && grep -rliaE -f "$PATTERNS" build/release/Swoop.app || true) | cut -c1-160)
rm -f "$PATTERNS"
[ -z "$HITS" ] || { printf '%s\n' "$HITS" >&2; die "private words found (above); nothing was published"; }
echo "clean: $(find "$TARGET" -type f ! -path '*/.git/*' | wc -l | tr -d ' ') files and the app"

say "What changes in the public repository"
git -C "$TARGET" add -A
git -C "$TARGET" status --short | head -40
[ -z "$(git -C "$TARGET" status --porcelain)" ] && echo "(no file changes)"

DEFAULT_NOTES="Install: open the DMG and drag Swoop into Applications. The first time, macOS says it can't check the app (it isn't notarized yet): System Settings › Privacy & Security › Open Anyway. Already installed? Right-click Swoop in the Dock › Open Console › Updates.

Needs macOS 14 or later on Apple silicon. Something not working? Console › Diagnostics › Export logs, and attach the zip to an issue."
BODY="${NOTES:+$NOTES

}$DEFAULT_NOTES"

if [ "$DRY" = 1 ]; then
  rm -rf "$TARGET"
  say "Dry run: nothing was committed, pushed or released"
  if [ "$FILES" = 1 ]; then echo "Would commit \"$NOTES\" in $PUBLIC_DIR and push to $PUBLIC_REPO (no release)."
  else echo "Would commit \"Swoop $VERSION\" in $PUBLIC_DIR, push to $PUBLIC_REPO, and release v$VERSION with $DMG."; fi
  exit 0
fi

say "Publishing"
MSG="Swoop $VERSION"; [ "$FILES" = 1 ] && MSG="$NOTES"
[ -n "$COMMIT_TRAILER" ] && MSG="$MSG"$'\n\n'"$COMMIT_TRAILER"
git -C "$PUBLIC_DIR" commit -q -m "$MSG" || echo "(no file changes to commit)"
git -C "$PUBLIC_DIR" push -q origin HEAD
if [ "$FILES" = 1 ]; then echo "Updated: https://github.com/$PUBLIC_REPO"; exit 0; fi
gh release create "v$VERSION" "$DMG" -R "$PUBLIC_REPO" --title "Swoop $VERSION" --notes "$BODY"
echo "Released: https://github.com/$PUBLIC_REPO/releases/tag/v$VERSION"

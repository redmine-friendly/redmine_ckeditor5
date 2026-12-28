#!/usr/bin/env bash
# Release flow: feature branch -> dev -> main. Merging dev into main publishes the release.
#   script/release.sh prepare [--dry-run] X.Y.Z   on dev: set version, date the changelog, push, open the PR to main
#   script/release.sh check                       CI on a PR to main: is this a valid release?
#   script/release.sh publish                     CI after the merge: tag, GitHub Release, ZIP
# The public redmine-friendly repositories and production are separate, manual steps.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "REFUSING: $1" >&2; exit 1; }
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+(-fork\.[0-9]+)?$'
if [ -f init.rb ]; then
  FILE=init.rb
  NAME="$(sed -n 's/^Redmine::Plugin\.register :\([a-z0-9_]*\).*/\1/p' init.rb)"; DIR="$NAME"
else
  FILE=package.json; NAME="$(sed -n 's/^  "name": "\(.*\)",$/\1/p' package.json)"; DIR=redmine_friendly
fi
[ -n "$NAME" ] || fail "cannot read the plugin name"

read_version() {
  if [ "$FILE" = init.rb ]; then sed -n "s/^  version '\(.*\)'\$/\1/p"; else sed -n 's/^  "version": "\(.*\)",$/\1/p'; fi | head -1
}
# Changelog text under one heading: "## [1.2.3] - date" or "## 1.2.3 ... date"
section() {
  awk -v want="$1" '/^## /{h=$2; gsub(/[][]/, "", h); f=(h==want); next} f' CHANGELOG.md | sed -e '/./,$!d'
}
heading() { awk -v want="$1" '/^## /{h=$2; gsub(/[][]/, "", h); if (h==want) {print; exit}}' CHANGELOG.md; }
has_items() { grep -qE '^[-*] '; }
higher() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }
tag_exists() { git rev-parse -q --verify "refs/tags/v$1" >/dev/null; }

check_release() {
  [[ "$V" =~ $VERSION_RE ]] || fail "bad version '$V' in $FILE"
  heading "$V" | grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}$' || fail "CHANGELOG.md has no dated section for $V"
  section "$V" | has_items || fail "the changelog section for $V is empty"
  ! section Unreleased | has_items || fail "[Unreleased] still has items; run script/release.sh prepare on dev again"
}

CMD="${1:-}"; [ $# -gt 0 ] && shift
V="$(read_version < "$FILE")"
case "$CMD" in
prepare)
  DRY=0; NEW=""
  for a in "$@"; do if [ "$a" = --dry-run ]; then DRY=1; else NEW="$a"; fi; done
  [[ "$NEW" =~ $VERSION_RE ]] || fail "version must be X.Y.Z (got '$NEW')"
  [ "$(git branch --show-current)" = dev ] || fail "not on branch dev"
  [ -z "$(git status --porcelain --untracked-files=no)" ] || fail "uncommitted changes"
  git fetch -q --tags origin dev main
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/dev)" ] || fail "dev differs from origin/dev"
  ! tag_exists "$NEW" || fail "tag v$NEW exists"
  higher "$NEW" "$(git show "origin/main:$FILE" | read_version)" || fail "$NEW is not higher than the version on main"
  FROM=Unreleased; section Unreleased | has_items || FROM="$V"
  if [ "$FROM" = "$V" ]; then
    ! tag_exists "$V" && section "$V" | has_items || fail "nothing to release: [Unreleased] in CHANGELOG.md is empty"
  fi
  echo "release $NEW of $NAME"; section "$FROM"
  if [ "$DRY" = 1 ]; then echo "DRY RUN: nothing changed"; exit 0; fi

  TODAY="$(date +%Y-%m-%d)"
  awk -v from="$FROM" -v v="$NEW" -v d="$TODAY" '
    /^## / {h=$2; gsub(/[][]/, "", h); if (h==from && !done) {done=1
      if (from=="Unreleased") print $0 "\n"
      if ($2 ~ /^\[/) print "## [" v "] - " d; else print "## " v " - " d
      next}} {print}' CHANGELOG.md > CHANGELOG.md.tmp && mv CHANGELOG.md.tmp CHANGELOG.md
  if [ "$FILE" = init.rb ]; then OLD="$V" NEW="$NEW" perl -pi -e "s/^  version '\\Q\$ENV{OLD}\\E'\$/  version '\$ENV{NEW}'/" init.rb; fi
  if [ -f package.json ]; then
    OLD="$V" NEW="$NEW" perl -0pi -e 's/"version": "\Q$ENV{OLD}\E"/"version": "$ENV{NEW}"/' package.json
    # the first two versions in the lock file belong to this package
    if [ -f package-lock.json ]; then OLD="$V" NEW="$NEW" perl -0pi -e 'my $n=0; s/("version": ")([^"]*)(")/$n++ < 2 && $2 eq $ENV{OLD} ? "$1$ENV{NEW}$3" : "$1$2$3"/ge' package-lock.json; fi
  fi
  V="$(read_version < "$FILE")"; [ "$V" = "$NEW" ] || fail "could not set the version in $FILE"
  check_release
  git add -u; git commit -q -m "chore: release $NEW"
  git push -q origin dev
  REPO="$(git remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')"
  section "$NEW" | gh pr create --repo "$REPO" --base main --head dev --title "release: $NEW" --body-file - \
    || { N="$(gh pr list --repo "$REPO" --base main --head dev --json number --jq '.[0].number')"
         [ -n "$N" ] || fail "could not open the pull request"
         section "$NEW" | gh pr edit "$N" --repo "$REPO" --title "release: $NEW" --body-file -; }
  echo "NEXT: test on TEST, then merge the pull request with a merge commit. That publishes v$NEW." ;;
check)
  [ -z "${HEAD_REF:-}" ] || { [ "$HEAD_REF" = dev ] && [ "${HEAD_REPO:-}" = "${GITHUB_REPOSITORY:-}" ]; } || fail "only dev is merged into main; change the base of this pull request to dev"
  check_release
  ! tag_exists "$V" || fail "v$V is already released; run script/release.sh prepare on dev"
  if git rev-parse -q --verify origin/main >/dev/null; then
    higher "$V" "$(git show "origin/main:$FILE" | read_version)" || fail "$V is not higher than the version on main"
  fi
  echo "OK: merging publishes v$V" ;;
publish)
  if tag_exists "$V"; then
    [ "$(git rev-parse "v$V^{commit}")" = "$(git rev-parse HEAD)" ] || { echo "v$V is already released, nothing to do"; exit 0; }
  else
    check_release
    git tag -a "v$V" -m "$NAME $V"
    git push -q origin "v$V"
  fi
  if gh release view "v$V" >/dev/null 2>&1; then echo "release v$V exists"; exit 0; fi
  TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
  section "$V" > "$TMP/notes.md"
  git archive --format=zip --prefix="$DIR/" -o "$TMP/$NAME-$V.zip" "v$V"
  gh release create "v$V" --verify-tag --title "$NAME $V" --notes-file "$TMP/notes.md" "$TMP/$NAME-$V.zip"
  echo "published v$V" ;;
*) sed -n '2,6p' "$0"; exit 2 ;;
esac

#!/usr/bin/env bash
# Check the release branch, and create the release commit and tag locally; or, with
# INCREMENT=most-recent-tag, check out the existing release commit of the version in package.json. Nothing is pushed.
#
# Environment: INCREMENT, PREID (optional, for the pre* increments), BRANCH, GIT_USER_NAME, GIT_USER_EMAIL, NPM_VERSION (empty: keep the installed npm),
# TESTED_COMMIT (optional: fail unless the release is based on this commit)
set -euo pipefail

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# The former name.
[ "${INCREMENT:-}" != retry ] || INCREMENT=most-recent-tag

case "${INCREMENT:-}" in
  patch | minor | major | most-recent-tag) prerelease_increment=false ;;
  premajor | preminor | prepatch | prerelease) prerelease_increment=true ;;
  *) fail "Invalid increment '${INCREMENT:-}': choose patch, minor, major, premajor, preminor, prepatch, prerelease or most-recent-tag." ;;
esac
if [ -n "${PREID:-}" ]; then
  # A single prerelease identifier, as SemVer allows; npm adds the number.
  [[ "$PREID" =~ ^[0-9A-Za-z][0-9A-Za-z-]*$ ]] || fail "Invalid preid '$PREID': use letters, digits and hyphens, such as beta or rc."
  [[ ! "$PREID" =~ ^0[0-9]+$ ]] || fail "Invalid preid '$PREID': a number cannot start with 0."
  [ "$prerelease_increment" = true ] || fail 'The preid only applies to premajor, preminor, prepatch and prerelease.'
fi
require_branch "${BRANCH:-}"
[ -f package.json ] || fail 'No package.json in the working directory.'

git diff --quiet HEAD -- || fail 'The work tree has changes; run prepare directly after checkout.'

branch_commit=$(remote_branch_commit "$BRANCH") || fail "Could not read branch $BRANCH from origin."
[ "$branch_commit" = "$(git rev-parse HEAD)" ] ||
  fail "The checked out commit is not the head of $BRANCH. Start a new workflow run on $BRANCH; do not re-run an old one."

# Fail unless the release is based on the tested commit: the release commit's parent, or for most-recent-tag the tagged commit.
require_tested() {
  [ -n "${TESTED_COMMIT:-}" ] || return 0
  local tested
  [[ "$TESTED_COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "Invalid tested commit '$TESTED_COMMIT': give its full SHA."
  tested=$(git rev-parse --verify --quiet --end-of-options "$TESTED_COMMIT^{commit}") || tested=$TESTED_COMMIT
  [ "$tested" = "$1" ] || fail "Tested $TESTED_COMMIT, but the release would be based on $1. Start a new workflow run."
}

if [ "$INCREMENT" != most-recent-tag ]; then
  require_tested "$branch_commit"
fi

if [ -n "${NPM_VERSION:-}" ]; then
  npm install --global --ignore-scripts --registry="$REGISTRY" "npm@$NPM_VERSION"
fi

if [ "$INCREMENT" = most-recent-tag ]; then
  version=$(package_field version)
  tag="v$version"
  tag_commit=$(remote_tag_commit "$tag") || fail "Could not read tag $tag from origin."
  [ -n "$tag_commit" ] || fail "Nothing to release again: there is no tag $tag on origin. Choose patch, minor or major."

  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    git fetch --quiet --no-tags --unshallow origin "refs/heads/$BRANCH"
  fi
  git fetch --quiet --no-tags origin "+refs/tags/$tag:refs/tags/$tag"
  git merge-base --is-ancestor "$tag_commit" HEAD || fail "Tag $tag is not part of $BRANCH."

  # The branch may have moved on since the release; publish what was tagged.
  git checkout --quiet --detach "$tag_commit"
  [ "$(package_field version)" = "$version" ] || fail "The package version at tag $tag is not $version."
  require_tested "$tag_commit"
else
  export GIT_AUTHOR_NAME="${GIT_USER_NAME:?}" GIT_AUTHOR_EMAIL="${GIT_USER_EMAIL:?}"
  export GIT_COMMITTER_NAME="$GIT_USER_NAME" GIT_COMMITTER_EMAIL="$GIT_USER_EMAIL"
  # Explicit options, so that an .npmrc cannot change the result.
  version_options=(--message 'chore: release v%s' --tag-version-prefix=v
    --git-tag-version --no-sign-git-tag --no-commit-hooks --ignore-scripts)
  if [ "$prerelease_increment" = true ]; then
    version_options+=(--preid "${PREID:-}")
  fi
  npm version "$INCREMENT" "${version_options[@]}"
  version=$(package_field version)
  tag="v$version"
  # Find out now, rather than when pushing after the package has been staged.
  tag_commit=$(remote_tag_commit "$tag") || fail "Could not read tag $tag from origin."
  [ -z "$tag_commit" ] || fail "Tag $tag already exists on origin, at $tag_commit."
fi

set_output version "$version"
set_output tag "$tag"
set_output commit "$(git rev-parse HEAD)"
if is_prerelease "$version"; then set_output prerelease true; else set_output prerelease false; fi

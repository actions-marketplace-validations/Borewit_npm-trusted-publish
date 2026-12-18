#!/usr/bin/env bash
# Publish or stage the release commit made by prepare.sh, and push it with its tag.
#
#   stage:   npm stage publish, then push. A failed staging leaves nothing on GitHub, and a
#            staged package can still be rejected when the push fails.
#   publish: push, then npm publish. A published version cannot be withdrawn, but publishing
#            can be retried from the pushed tag.
#
# Environment: MODE (stage or publish), DIST_TAG (optional), BRANCH, NPM_USER (optional, to link to the staged packages)
set -euo pipefail

# shellcheck source=scripts/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

npm_outcome=skipped
push_outcome=skipped

write_outputs() {
  set_output npm-outcome "$npm_outcome"
  set_output push-outcome "$push_outcome"
}
trap write_outputs EXIT

# Arguments: title, followed by one sentence per argument.
summary() {
  local title=$1
  shift
  {
    echo "### $title"
    echo ''
    printf '%s\n' "$@"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
}

# Arguments as for summary.
fail_with_summary() {
  summary "$@"
  fail "$1. See the job summary for how to continue."
}

# Set release_state to pushed, not-pushed, or unknown when the remote cannot be asked.
# The release is pushed when the branch contains the release commit (it may have moved on since)
# and the tag points to it.
read_release_state() {
  release_state=unknown
  remote_branch=
  remote_tag=
  git fetch --quiet --no-tags origin "refs/heads/$BRANCH" || return 0
  remote_branch=$(git rev-parse FETCH_HEAD)
  remote_tag=$(remote_tag_commit "$tag") || return 0
  if [ "$remote_tag" = "$commit" ] && git merge-base --is-ancestor "$commit" "$remote_branch"; then
    release_state=pushed
  else
    release_state=not-pushed
  fi
}

# Set npm_state to published, not-found, or unknown on any other answer, such as a network failure.
# What npm logs is shown only when unknown: not-found is expected for a new version, but npm logs it as an error.
read_npm_state() {
  local json log
  log=$(mktemp)
  # With --json npm reports an error as JSON on stdout as well.
  json=$(npm view "$name@$version" version --json --prefer-online "${registry_options[@]}" 2> "$log") || true
  npm_state=$(VERSION="$version" node -e '
    let answer;
    try { answer = JSON.parse(require("node:fs").readFileSync(0, "utf8")); } catch {}
    console.log(answer === process.env.VERSION ? "published"
      : answer?.error?.code === "E404" ? "not-found" : "unknown");
  ' <<< "$json")
  if [ "$npm_state" = unknown ]; then
    cat "$log" >&2
  fi
  rm -f "$log"
}

# Atomic: when the branch has moved, neither commit nor tag is pushed.
# The lease requires the branch to be at the parent of the release commit, as was checked before. Fast-forward only
# is not enough: when the branch was reset to an earlier commit, the push would restore the removed commits.
# Set push_outcome to pushed, failed, or unknown.
push_release() {
  if git push --atomic --force-with-lease="refs/heads/$BRANCH:$(git rev-parse "$commit^")" \
    origin "$commit:refs/heads/$BRANCH" "refs/tags/$tag"; then
    push_outcome=pushed
    return 0
  fi
  # The push can have arrived nonetheless, for example when the connection dropped before the acknowledgement.
  read_release_state
  case "$release_state" in
    pushed)
      echo "::warning::The push reported a failure, but $BRANCH and $tag are up to date on origin."
      push_outcome=pushed
      ;;
    not-pushed) push_outcome=failed ;;
    *) push_outcome=unknown ;;
  esac
}

case "${MODE:-}" in
  stage | publish) ;;
  *) fail "Invalid mode '${MODE:-}': choose stage or publish." ;;
esac
require_branch "${BRANCH:-}"

name=$(package_field name)
version=$(package_field version)
tag="v$version"
commit=$(git rev-parse HEAD)
staged_packages='staged packages on npmjs.com'
if [ -n "${NPM_USER:-}" ]; then
  staged_packages="[staged packages](https://www.npmjs.com/settings/$NPM_USER/staged-packages)"
fi
registry_options=(--registry="$REGISTRY")
if [[ "$name" == @*/* ]]; then
  # A registry configured for the scope, for example in an .npmrc, takes precedence over --registry.
  registry_options+=("--${name%%/*}:registry=$REGISTRY")
fi
# Explicitly no dry run: with dry-run in an .npmrc, npm reports success without sending anything.
npm_options=(--dry-run=false --ignore-scripts --access public --provenance "${registry_options[@]}")
# Without --tag npm uses latest, and refuses a version below the highest one; keep that check for releases.
# npm refuses a prerelease without --tag.
dist_tag=${DIST_TAG:-}
same_tag='' # Advice for a new run: the dist-tag is not part of the release on GitHub.
if [ -n "$dist_tag" ]; then
  [ "$dist_tag" != latest ] || fail 'The dist-tag cannot be latest: leave it empty, so that npm keeps refusing a version below the highest one.'
  # Checked here, as npm does so only after the push. It refuses a dist-tag which is also a version range, such as v1 or x.
  if [[ ! "$dist_tag" =~ ^[A-Za-z][0-9A-Za-z._-]*$ ]] || [[ "$dist_tag" =~ ^v*([0-9]+|[xX])(\.|$) ]]; then
    fail "Invalid dist-tag '$dist_tag': start with a letter, use letters, digits, dots, hyphens and underscores, and no version such as v1."
  fi
  same_tag=" and dist-tag \`$dist_tag\`"
elif is_prerelease "$version"; then
  dist_tag=next
fi
under_tag=''
if [ -n "$dist_tag" ]; then
  npm_options+=(--tag "$dist_tag")
  under_tag=" under the dist-tag \`$dist_tag\`"
fi

set_output version "$version"
set_output tag "$tag"
set_output commit "$commit"

# --- Release check: nothing has been sent to npm or GitHub yet ---

[ "$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}")" = "$commit" ] ||
  fail "The checked out commit is not tagged $tag; run the prepare action first."

if ! git diff --quiet HEAD --; then
  git status --short --untracked-files=no
  fail 'The work tree has changes: the install, build or test steps modified committed files.'
fi

read_release_state
case "$release_state" in
  pushed) push_outcome=already-pushed ;; # most-recent-tag
  not-pushed)
    [ -z "$remote_tag" ] || fail "Tag $tag on origin is at $remote_tag instead of the release commit."
    [ "$remote_branch" = "$(git rev-parse "$commit^")" ] ||
      fail "$BRANCH has moved. Start a new workflow run on $BRANCH."
    ;;
  *) fail "Could not read $BRANCH and $tag from origin. Nothing was published or pushed." ;;
esac

read_npm_state
case "$npm_state" in
  published)
    if [ "$push_outcome" = already-pushed ]; then
      npm_outcome=already-published
      summary "$name $version is already on npm" 'The release commit and tag are on GitHub; there was nothing left to do.'
      exit 0
    fi
    fail "$name $version is already on npm, but its release is not on $BRANCH. Correct the version in package.json first."
    ;;
  not-found) ;;
  *) fail "Could not determine whether $name $version is on npm. Nothing was published or pushed." ;;
esac

# --- Stage, then push ---

if [ "$MODE" = stage ]; then
  if ! npm stage publish "${npm_options[@]}"; then
    npm_outcome=failed
    if [ "$push_outcome" = already-pushed ]; then
      fail_with_summary "Staging $name $version failed" \
        "The release commit and tag \`$tag\` were already on GitHub." \
        "npm may have staged the package nonetheless: if it is listed in $staged_packages, approve or reject it there." \
        "Otherwise start a new run with increment \`most-recent-tag\`$same_tag."
    fi
    fail_with_summary "Staging $name $version failed" \
      "The release commit and tag \`$tag\` are not pushed." \
      "npm may have staged the package nonetheless: if it is listed in $staged_packages, reject it there before starting a new run."
  fi
  npm_outcome=staged

  [ "$push_outcome" = already-pushed ] || push_release
  case "$push_outcome" in
    failed)
      fail_with_summary "$name $version staged, but the release is not pushed" \
        "The release commit \`$commit\` and tag \`$tag\` are not both on GitHub:" \
        "$BRANCH is at \`$remote_branch\`, and the tag at \`${remote_tag:-missing}\`." \
        "Reject the package in $staged_packages, and start a new run on $BRANCH."
      ;;
    unknown)
      fail_with_summary "$name $version staged, but it is unknown whether the release is pushed" \
        'The push reported a failure, and GitHub could not be asked whether it went through.' \
        "Check whether $BRANCH contains the release commit \`$commit\` and the tag \`$tag\` points to it." \
        "If both are true, approve the package in $staged_packages; otherwise reject it and start a new run on $BRANCH."
      ;;
  esac

  summary "$name $version staged" \
    "The release commit and tag \`$tag\` are on GitHub." \
    "Review the package in $staged_packages: it becomes public$under_tag once approved."
  exit 0
fi

# --- Push, then publish ---

[ "$push_outcome" = already-pushed ] || push_release
case "$push_outcome" in
  failed)
    fail_with_summary "$name $version not released: the push failed" \
      "Nothing was published, and the release commit and tag \`$tag\` are not both on GitHub:" \
      "$BRANCH is at \`$remote_branch\`, and the tag at \`${remote_tag:-missing}\`." \
      "Start a new run on $BRANCH once the cause is solved, for example when $BRANCH moved or is protected."
    ;;
  unknown)
    fail_with_summary "$name $version not published: it is unknown whether the release is pushed" \
      'Nothing was published: the push reported a failure, and GitHub could not be asked whether it went through.' \
      "Check whether $BRANCH contains the release commit \`$commit\` and the tag \`$tag\` points to it." \
      "If both are true, start a new run with increment \`most-recent-tag\`$same_tag; otherwise start a new run with the original increment."
    ;;
esac

if ! npm publish "${npm_options[@]}"; then
  # npm can have published the package although the command failed.
  read_npm_state
  if [ "$npm_state" != published ]; then
    npm_outcome=failed
    fail_with_summary "Publishing $name $version failed" \
      "The release commit and tag \`$tag\` are on GitHub, but the package was not found on npm." \
      "Start a new run with increment \`most-recent-tag\`$same_tag: it publishes the existing tag, or does nothing when the version turns out to be on npm." \
      'Do not choose another increment, as that releases the next version.'
  fi
  echo "::warning::npm publish reported a failure, but $name $version is on npm."
fi
npm_outcome=published
summary "$name $version published" \
  "The release commit and tag \`$tag\` are on GitHub, and the [package](https://www.npmjs.com/package/$name/v/$version) is public$under_tag."

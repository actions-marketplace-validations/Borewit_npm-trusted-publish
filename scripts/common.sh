# shellcheck shell=bash
# Shared by prepare.sh and publish.sh; source it, do not run it.

export REGISTRY=https://registry.npmjs.org

fail() {
  # One line, so GitHub shows all of it as an annotation.
  echo "::error::$1" >&2
  exit 1
}

set_output() {
  echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/stdout}"
}

package_field() {
  node -p "JSON.parse(require('node:fs').readFileSync('package.json', 'utf8'))['$1'] ?? ''"
}

require_branch() {
  [ -n "$1" ] || fail 'No release branch: set the branch input.'
  git check-ref-format "refs/heads/$1" || fail "Invalid release branch '$1'."
}

# True when the version is a prerelease, such as 2.0.0-beta.0.
is_prerelease() {
  local version=${1%%+*}
  [[ "$version" == *-* ]]
}

# Print the commit the branch is at on the remote. Fails when the remote cannot be asked.
remote_branch_commit() {
  local refs
  # Capture before cutting, so that a failing ls-remote cannot go unnoticed in a pipe.
  refs=$(git ls-remote --exit-code origin "refs/heads/$1") || return 1
  printf '%s\n' "${refs%%[[:space:]]*}"
}

# Print the commit the tag points to on the remote, or nothing when there is no such tag.
# Fails when the remote cannot be asked.
remote_tag_commit() {
  local refs
  refs=$(git ls-remote origin "refs/tags/$1" "refs/tags/$1^{}") || return 1
  # The peeled ref (^{}) is the commit an annotated tag points to; a lightweight tag has none.
  awk 'NF { if ($2 ~ /\^\{\}$/) peeled = $1; else plain = $1 }
       END { print (peeled != "" ? peeled : plain) }' <<< "$refs"
}

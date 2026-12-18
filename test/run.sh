#!/usr/bin/env bash
# Tests the scripts against local bare repositories, with stubs for npm and git.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REAL_GIT=$(command -v git)
REAL_NPM=$(command -v npm)
export REAL_GIT REAL_NPM
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Independent of the configuration of whoever runs the tests.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export npm_config_update_notifier=false
# Only the npm configuration of a test applies.
unset npm_config_preid NPM_CONFIG_PREID
export npm_config_userconfig=/dev/null

tests=0
failures=0

# Start a test with a new origin and checkout of a package at version 1.2.3.
scenario() {
  label=$1
  tests=$((tests + 1))
  dir="$work/$tests"
  export STUB_DIR="$dir/stub"
  mkdir -p "$STUB_DIR"
  touch "$STUB_DIR/log"
  git init --quiet --bare --initial-branch=master "$dir/origin"
  git init --quiet --initial-branch=master "$dir/repo"
  cd "$dir/repo" || exit 1
  echo '{"name":"@test/pkg","version":"1.2.3"}' > package.json
  git add package.json
  git commit --quiet --message initial
  git remote add origin "$dir/origin"
  git push --quiet origin master
  base=$(git rev-parse HEAD)
}

# Add a commit to master on origin, as someone else.
cat > "$work/move-branch" <<'MOVE'
set -e
clone=$(mktemp -d "$STUB_DIR/clone.XXXX")
"$REAL_GIT" clone --quiet "$STUB_DIR/../origin" "$clone"
"$REAL_GIT" -C "$clone" commit --quiet --allow-empty --message other
"$REAL_GIT" -C "$clone" push --quiet origin master
MOVE
move_branch() { bash "$work/move-branch"; }

# Run a script with the stubs, leaving status, $dir/output, $dir/summary and $dir/console.
run() {
  local script=$1
  shift
  : > "$dir/output"
  : > "$dir/summary"
  status=0
  env PATH="$root/test/stubs:$PATH" GITHUB_OUTPUT="$dir/output" GITHUB_STEP_SUMMARY="$dir/summary" \
    BRANCH=master GIT_USER_NAME='Release Bot' GIT_USER_EMAIL=bot@example.com NPM_USER=someone "$@" \
    "$root/scripts/$script.sh" > "$dir/console" 2>&1 || status=$?
}
prepare() { run prepare INCREMENT="$1"; }
publish() { run publish MODE="$1"; }

# Check a condition: description, then a command.
check() {
  local description=$1
  shift
  if ! "$@"; then
    failures=$((failures + 1))
    echo "FAIL: $label: $description"
    sed 's/^/    /' "$dir/console" "$dir/summary"
  fi
}
succeeds() { check 'exits with 0' test "$status" -eq 0; }
fails() { check 'exits with 1' test "$status" -eq 1; }
output() { check "output $1=$2" grep -qxF "$1=$2" "$dir/output"; }
says() { check "console contains '$1'" grep -qF -- "$1" "$dir/console"; }
silent_on() { check "console does not contain '$1'" test "$(grep -cF -- "$1" "$dir/console")" -eq 0; }
advises() { check "summary contains '$1'" grep -qF -- "$1" "$dir/summary"; }
# The sequence of publishing and pushing, for example "stage push".
calls() {
  local actual
  actual=$(awk '$2 != "install" { printf "%s%s", sep, $2; sep = " " }' "$STUB_DIR/log")
  check "calls are '$1', not '$actual'" test "$actual" = "$1"
}
origin() { git -C "$dir/origin" "$@"; }
released() {
  check 'master is at the release commit' test "$(origin rev-parse master)" = "$(git rev-parse HEAD)"
  check 'tag is at the release commit' test "$(origin rev-parse --verify --quiet 'v1.2.4^{commit}')" = "$(git rev-parse HEAD)"
}
no_tag() { check 'origin has no tag' test -z "$(origin tag)"; }
untouched() {
  no_tag
  check 'master is unchanged' test "$(origin rev-parse master)" = "$base"
}

### prepare

for expected in patch:1.2.4 minor:1.3.0 major:2.0.0; do
  scenario "prepare ${expected%:*}"
  prepare "${expected%:*}"
  succeeds
  output version "${expected#*:}"
  output tag "v${expected#*:}"
  output commit "$(git rev-parse HEAD)"
  check 'commit message' test "$(git log -1 --format=%s)" = "chore: release v${expected#*:}"
  check 'author' test "$(git log -1 --format='%an %ae %cn')" = 'Release Bot bot@example.com Release Bot'
  check 'one commit on top' test "$(git rev-parse HEAD^)" = "$base"
  untouched
done

for expected in premajor:beta:2.0.0-beta.0 preminor:rc:1.3.0-rc.0 prepatch:alpha:1.2.4-alpha.0 prerelease:beta:1.2.4-beta.0 prepatch::1.2.4-0; do
  IFS=: read -r increment preid version <<< "$expected"
  scenario "prepare $increment with preid '$preid'"
  run prepare INCREMENT="$increment" PREID="$preid"
  succeeds
  output version "$version"
  output tag "v$version"
  output prerelease true
done

scenario 'prepare continues a prerelease'
echo '{"name":"@test/pkg","version":"2.0.0-beta.0"}' > package.json
git commit --quiet --all --message beta && git push --quiet origin master
prepare prerelease
succeeds
output version 2.0.0-beta.1

scenario 'prepare releases a prerelease as stable'
echo '{"name":"@test/pkg","version":"2.0.0-rc.1"}' > package.json
git commit --quiet --all --message rc && git push --quiet origin master
prepare major
succeeds
output version 2.0.0
output prerelease false

# shellcheck disable=SC2016
for preid in 'beta.1' '-beta' 'b eta' '01' '$(touch injected)' 'beta;x'; do
  scenario "prepare refuses preid '$preid'"
  run prepare INCREMENT=prerelease PREID="$preid"
  fails
  says 'Invalid preid'
  check 'no commit' test "$(git rev-parse HEAD)" = "$base"
done

scenario 'prepare ignores a preid in an .npmrc'
echo '{"name":"@test/pkg","version":"2.0.0-beta.0"}' > package.json
echo 'preid=rc' > .npmrc
git add . && git commit --quiet --message beta && git push --quiet origin master
prepare prerelease
succeeds
output version 2.0.0-beta.1

scenario 'prepare refuses a preid without a prerelease increment'
run prepare INCREMENT=patch PREID=beta
fails
says 'preid only applies to'

scenario 'prepare ignores the tag prefix and scripts of the project'
echo 'tag-version-prefix=x' > .npmrc
echo '{"name":"@test/pkg","version":"1.2.3","scripts":{"version":"touch ran","preversion":"touch ran"}}' > package.json
git add . && git commit --quiet --message config && git push --quiet origin master
prepare patch
succeeds
check 'tag exists' git rev-parse --verify --quiet v1.2.4
check 'scripts did not run' test ! -e ran

scenario 'prepare installs npm'
run prepare INCREMENT=patch NPM_VERSION=^11.15.0
succeeds
check 'npm installed' grep -q 'npm install --global .*npm@^11.15.0' "$STUB_DIR/log"

for increment in '' 1.2.3 pre minor,major '$(touch injected)'; do
  scenario "prepare refuses increment '$increment'"
  prepare "$increment"
  fails
  says 'Invalid increment'
  check 'no commit' test "$(git rev-parse HEAD)" = "$base"
done

scenario 'prepare refuses a moved branch'
move_branch
prepare patch
fails
says 'not the head of master'

scenario 'prepare with unreachable remote'
touch "$STUB_DIR/remote-down"
prepare patch
fails
says 'Could not read branch master'

scenario 'prepare without branch'
run prepare INCREMENT=patch BRANCH=
fails
says 'No release branch'

scenario 'prepare refuses a tag which is only on origin'
git tag v1.2.4 && git push --quiet origin v1.2.4 && git tag --delete v1.2.4 > /dev/null
prepare patch
fails
says 'Tag v1.2.4 already exists'

scenario 'prepare with the tested commit'
run prepare INCREMENT=patch TESTED_COMMIT="$base"
succeeds
check 'parent of the release commit is the tested commit' test "$(git rev-parse HEAD^)" = "$base"

scenario 'prepare refuses another tested commit'
git commit --quiet --allow-empty --message tested && tested=$(git rev-parse HEAD) && git reset --quiet --hard "$base"
run prepare INCREMENT=patch TESTED_COMMIT="$tested"
fails
says "Tested $tested, but the release would be based on $base"
check 'no commit' test "$(git rev-parse HEAD)" = "$base"

# shellcheck disable=SC2016
for tested in 0000000000000000000000000000000000000000 nonsense '--all' '$(touch injected)' HEAD; do
  scenario "prepare refuses tested commit '$tested'"
  run prepare INCREMENT=patch TESTED_COMMIT="$tested"
  fails
  check 'no commit' test "$(git rev-parse HEAD)" = "$base"
  check 'nothing injected' test ! -e injected
done

scenario 'most-recent-tag without a tag'
prepare most-recent-tag
fails
says 'Nothing to release again'

### publish: release check, for both modes

for mode in stage publish; do
  scenario "$mode without prepare"
  publish $mode
  fails
  says 'run the prepare action first'
  calls ''

  scenario "$mode with changed work tree"
  prepare patch
  echo ' ' >> package.json
  publish $mode
  fails
  says 'The work tree has changes'
  calls ''

  scenario "$mode with staged changes"
  prepare patch
  echo new > new && git add new
  publish $mode
  fails
  says 'The work tree has changes'
  calls ''

  scenario "$mode with branch moved before"
  prepare patch
  move_branch
  publish $mode
  fails
  says 'master has moved'
  output npm-outcome skipped
  output push-outcome skipped
  calls ''
  no_tag

  scenario "$mode with unreachable remote"
  prepare patch
  touch "$STUB_DIR/remote-down"
  publish $mode
  fails
  says 'Could not read master'
  calls ''

  scenario "$mode with registry error"
  prepare patch
  touch "$STUB_DIR/registry-down"
  publish $mode
  fails
  says 'Could not determine whether @test/pkg 1.2.4 is on npm'
  says 'npm error code ECONNREFUSED'
  calls ''
  untouched

  scenario "$mode with version on npm, but release not pushed"
  prepare patch
  touch "$STUB_DIR/on-npm"
  publish $mode
  fails
  says 'its release is not on master'
  calls ''
  untouched
done

scenario 'invalid mode'
prepare patch
publish direct
fails
says 'Invalid mode'
calls ''

### publish: stage

scenario 'stage'
prepare patch
publish stage
succeeds
calls 'stage push'
released
output npm-outcome staged
output push-outcome pushed
output version 1.2.4
advises 'https://www.npmjs.com/settings/someone/staged-packages'
silent_on 'npm error'
check 'npm options' grep -qxF \
  'npm stage publish --dry-run=false --ignore-scripts --access public --provenance --registry=https://registry.npmjs.org --@test:registry=https://registry.npmjs.org' "$STUB_DIR/log"

scenario 'stage: npm command fails'
prepare patch
touch "$STUB_DIR/npm-fails"
publish stage
fails
calls 'stage'
untouched
output npm-outcome failed
output push-outcome skipped
advises 'reject it there before starting a new run'

scenario 'stage: branch moved after staging, so the push is rejected'
prepare patch
cp "$work/move-branch" "$STUB_DIR/on-npm-command"
publish stage
fails
calls 'stage push'
no_tag
output npm-outcome staged
output push-outcome failed
advises 'Reject the package'

scenario 'stage: branch reset after staging, so the push would restore removed commits'
git commit --quiet --allow-empty --message removed && git push --quiet origin master
prepare patch
echo "\"\$REAL_GIT\" -C '$dir/origin' update-ref refs/heads/master $base" > "$STUB_DIR/on-npm-command"
publish stage
fails
calls 'stage push'
untouched
output push-outcome failed
advises 'Reject the package'

scenario 'stage: push arrives, but reports a failure'
prepare patch
touch "$STUB_DIR/push-drops"
publish stage
succeeds
released
output push-outcome pushed
says '::warning::The push reported a failure'

scenario 'stage: push outcome unknown'
prepare patch
touch "$STUB_DIR/push-loses-remote"
publish stage
fails
output npm-outcome staged
output push-outcome unknown
advises 'otherwise reject it and start a new run'

### publish: dist-tags

npm_tag() {
  check "npm called with '--tag $1'" grep -qE "^npm (stage )?publish .*--tag $1( |$)" "$STUB_DIR/log"
}

# shellcheck disable=SC2016
for mode in stage publish; do
  scenario "$mode a prerelease under next"
  prepare preminor
  publish $mode
  succeeds
  npm_tag next
  advises 'under the dist-tag `next`'

  scenario "$mode a release without a dist-tag"
  prepare patch
  publish $mode
  succeeds
  check 'npm called without --tag' test "$(grep -c -- '--tag' "$STUB_DIR/log")" -eq 0

  for tag in v1-lts release-1.x; do
    scenario "$mode a release under $tag"
    prepare patch
    run publish MODE=$mode DIST_TAG=$tag
    succeeds
    npm_tag $tag
  done
done

scenario 'publish advises the same dist-tag for a new run'
prepare patch
touch "$STUB_DIR/npm-fails"
run publish MODE=publish DIST_TAG=v1-lts
fails
# shellcheck disable=SC2016
advises 'and dist-tag `v1-lts`'

# shellcheck disable=SC2016
for tag in latest 1 1.2.3 v1 v1.x x '^2' 'a b' '--force' '$(touch injected)'; do
  scenario "publish refuses dist-tag '$tag'"
  prepare patch
  run publish MODE=publish DIST_TAG="$tag"
  fails
  says 'dist-tag'
  calls ''
  untouched
  check 'nothing injected' test ! -e injected
done

### publish: direct

scenario 'publish an unscoped package'
sed -i.bak 's/@test\///' package.json && rm package.json.bak
git commit --quiet --all --message rename && git push --quiet origin master
prepare patch
publish publish
succeeds
check 'no scope option' grep -qxF \
  'npm publish --dry-run=false --ignore-scripts --access public --provenance --registry=https://registry.npmjs.org' "$STUB_DIR/log"

scenario 'publish'
prepare patch
publish publish
succeeds
calls 'push publish'
released
output npm-outcome published
output push-outcome pushed
check 'npm options' grep -qxF \
  'npm publish --dry-run=false --ignore-scripts --access public --provenance --registry=https://registry.npmjs.org --@test:registry=https://registry.npmjs.org' "$STUB_DIR/log"

scenario 'publish: push rejected'
prepare patch
printf '#!/bin/sh\nexit 1\n' > "$dir/origin/hooks/pre-receive"
chmod +x "$dir/origin/hooks/pre-receive"
publish publish
fails
calls 'push'
untouched
output npm-outcome skipped
output push-outcome failed
advises 'Nothing was published'

scenario 'publish: push arrives, but reports a failure'
prepare patch
touch "$STUB_DIR/push-drops"
publish publish
succeeds
calls 'push publish'
released

scenario 'publish: push outcome unknown'
prepare patch
touch "$STUB_DIR/push-loses-remote"
publish publish
fails
calls 'push'
output npm-outcome skipped
output push-outcome unknown
advises 'Nothing was published'

scenario 'publish: npm command fails, but the version is on npm'
prepare patch
touch "$STUB_DIR/npm-fails"
echo 'touch "$STUB_DIR/on-npm"' > "$STUB_DIR/on-npm-command"
publish publish
succeeds
output npm-outcome published
says '::warning::npm publish reported a failure'

scenario 'publish: npm command fails, then most-recent-tag after the branch moved on'
prepare patch
touch "$STUB_DIR/npm-fails"
publish publish
fails
calls 'push publish'
released
output npm-outcome failed
output push-outcome pushed
advises 'increment `most-recent-tag`'
release=$(git rev-parse HEAD)
move_branch
rm "$STUB_DIR/npm-fails"
: > "$STUB_DIR/log"
# A new run has a new, here shallow, checkout without tags.
git clone --quiet --depth 1 --no-tags "file://$dir/origin" "$dir/retry"
cd "$dir/retry" || exit 1
prepare most-recent-tag
succeeds
output version 1.2.4
output commit "$release"
check 'release commit is checked out' test "$(git rev-parse HEAD)" = "$release"
publish publish
succeeds
calls 'publish'
output npm-outcome published
output push-outcome already-pushed
# Once more, now that it is on npm.
touch "$STUB_DIR/on-npm"
: > "$STUB_DIR/log"
publish publish
succeeds
calls ''
output npm-outcome already-published

scenario 'most-recent-tag with the tested commit, and after the tag moved'
prepare patch
release=$(git rev-parse HEAD)
git push --quiet --atomic origin HEAD:master v1.2.4
git commit --quiet --allow-empty --message later && later=$(git rev-parse HEAD) && git push --quiet origin master
git clone --quiet "file://$dir/origin" "$dir/retry"
cd "$dir/retry" || exit 1
run prepare INCREMENT=most-recent-tag TESTED_COMMIT="$release"
succeeds
output commit "$release"
# Someone moves the tag between the test and the release job.
git -C "$dir/origin" tag --force v1.2.4 "$later" > /dev/null
git checkout --quiet master
run prepare INCREMENT=most-recent-tag TESTED_COMMIT="$release"
fails
says "Tested $release, but the release would be based on $later"

scenario 'most-recent-tag refuses a tag outside the branch'
git commit --quiet --allow-empty --message elsewhere
git tag v1.2.3 && git push --quiet origin v1.2.3
git reset --quiet --hard "$base"
prepare most-recent-tag
fails
says 'Tag v1.2.3 is not part of master'

scenario 'the former name retry still works'
prepare patch
git push --quiet --atomic origin HEAD:master v1.2.4
prepare retry
succeeds
output version 1.2.4

cd "$root" || exit 1
echo "$tests scenarios, $failures failed checks"
[ "$failures" -eq 0 ]

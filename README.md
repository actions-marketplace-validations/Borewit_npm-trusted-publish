# npm-trusted-publish

[![GitHub Marketplace](https://img.shields.io/badge/GitHub_Marketplace-npm_trusted_publish-blue?logo=github)](https://github.com/marketplace/actions/npm-trusted-publish)

GitHub actions to release an npm package from a workflow with [trusted publishing](https://docs.npmjs.com/trusted-publishers), so without an npm token.
They bump the version, stage or publish the package, push the release commit and tag, and explain in the job summary how to continue when a step fails.

This project uses trusted publishing to release; it does not configure the trusted publisher on npm for you.

There are two actions, and your own install, build and test steps run between them:

1. `Borewit/npm-trusted-publish/prepare` checks the release branch, bumps the version, and creates the release commit and tag locally.
2. `Borewit/npm-trusted-publish` checks that nothing changed in the meantime, sends the package to npm, and pushes the release commit and tag.

## Modes

| `mode` | Command | Order | Package is public |
|---|---|---|---|
| `stage` (default) | `npm stage publish` | stage, then push | after a maintainer approves it on npm |
| `publish` | `npm publish` | push, then publish | at once |

When staging fails, nothing is left behind on GitHub; when the push fails, the staged package can still be rejected.
A published version cannot be replaced, so in `publish` mode the push comes first: if publishing fails, it can be retried from the pushed tag.

## Usage

Configure the [trusted publisher](https://docs.npmjs.com/trusted-publishers) of the package on npm with your repository, the file name of this workflow and the environment `npm`, and allow the command of the mode you use.

Install, build and test in a separate job, without write access and without the right to request an npm token.
Your development dependencies run there, so code in one of them cannot push to your repository or publish your package.
The release job starts only after the tests have passed, installs no dependencies of your package, and releases the commit which was tested.

```yaml
name: Release to npm

on:
  workflow_dispatch:
    inputs:
      version:
        description: Version increment
        required: true
        default: patch
        type: choice
        options:
          - patch
          - minor
          - major
          - most-recent-tag

permissions:
  contents: read

concurrency:
  group: npm-publish
  cancel-in-progress: false

jobs:
  test:
    if: github.ref == 'refs/heads/master'
    runs-on: ubuntu-latest
    outputs:
      commit: ${{ steps.tested.outputs.commit }}
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
          persist-credentials: false

      - uses: actions/setup-node@v7
        with:
          node-version: 24.x

      - name: Check out the most recent release tag
        if: inputs.version == 'most-recent-tag'
        run: git checkout --detach "v$(node -p 'require("./package.json").version')"

      - run: npm ci
      - run: npm run build
      - run: npm test

      - name: Check that committed files are unchanged
        run: |
          git status --short --untracked-files=no
          git diff --quiet HEAD --

      - name: Record the tested commit
        id: tested
        run: |
          commit=$(git rev-parse HEAD)
          echo "commit=$commit" >> "$GITHUB_OUTPUT"

      - uses: actions/upload-artifact@v7
        with:
          name: build
          path: lib/ # what your build creates
          include-hidden-files: true
          if-no-files-found: error

  release:
    needs: test
    runs-on: ubuntu-latest
    environment: npm
    permissions:
      contents: write # push the release commit and tag
      id-token: write # trusted publishing
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0

      - uses: actions/setup-node@v7
        with:
          node-version: 24.x

      - uses: Borewit/npm-trusted-publish/prepare@v0.2.0
        with:
          increment: ${{ inputs.version }}
          tested-commit: ${{ needs.test.outputs.commit || 'missing' }}

      - uses: actions/download-artifact@v8
        with:
          name: build
          path: lib/

      - uses: Borewit/npm-trusted-publish@v0.2.0
        with:
          mode: stage
          npm-user: <your npm user>
```

Preferably replace `v0.2.0` by the full commit SHA of that release, the same for both actions, as they run with the right to publish your package; Dependabot can keep it up to date.

- `tested-commit` makes `prepare` fail unless the release is based on the tested commit: the branch moved, or for `most-recent-tag` the tag moved, while the tests ran.
  `|| 'missing'` makes it fail too when the test job did not report a commit, as an empty `tested-commit` skips the check.
- The test job fails when install, build or test change committed files, as the release job would not see those changes.
- `include-hidden-files` keeps files starting with a dot in the build output; upload only the files your package needs.
- The artifact does not keep executable permissions; npm restores them for the commands in `bin`, but if your build creates other executable files, pass them in a tar archive.
- A package with `bundleDependencies` needs those dependencies in the release job too, as npm packs them from `node_modules`.
- A package without a build step needs no artifact: leave out `npm run build`, the upload and the download.
- The build runs before the version bump, so it must not copy the version from `package.json` into the files it creates.
- The publish action fails when the downloaded files change files which are committed.
- The release still contains what your build tools created: this layout keeps them away from your repository and npm credentials, but cannot check their output.

Run `prepare` directly after the checkout and Node.js setup, before anything else: `most-recent-tag` checks out an earlier commit.

## Release the most recent tag again

Choose `most-recent-tag` to release the version which is already in `package.json` and tagged, such as `v1.2.4`, without a new version bump.

- In `publish` mode, use it when publishing failed after the release commit and tag were pushed: it publishes the tagged commit, or does nothing when the version turns out to be on npm.
- In `stage` mode a failed staging pushes nothing, so start a new run with the original increment instead.
  Use `most-recent-tag` only when the release commit and tag are on GitHub but the package did not become public, for example because the staged package was rejected.

Start a new workflow run for it; re-running the failed run is refused, because the branch has moved since.
The former name `retry` still works.

## Prereleases

Choose `premajor`, `preminor`, `prepatch` or `prerelease`, and optionally a `preid`, to release a version such as `2.0.0-beta.0`.
`prerelease` continues a prerelease (`2.0.0-beta.0` becomes `2.0.0-beta.1`), and `major` turns `2.0.0-rc.1` into the release `2.0.0`.

A prerelease is released under the dist-tag `next`, so `npm install` keeps installing `latest`; choose another one with the `dist-tag` input.
A release goes to `latest`; set `dist-tag` to release an older major version, for example under `v1-lts`, as npm refuses a version below the highest one under `latest`.
`dist-tag` itself cannot be `latest`, as npm skips that check when the dist-tag is given: leave it empty instead.
For a release, a dist-tag configured in `publishConfig` or an `.npmrc` still applies, as with `npm publish`; a prerelease ignores it.

The dist-tag is not part of the release on GitHub: for `most-recent-tag`, choose the same `dist-tag` again.

To choose the prerelease identifier when starting the workflow, add an input:

```yaml
      preid:
        description: Prerelease identifier, such as beta or rc
        type: string
        default: ''
```

and pass it to `prepare` with `preid: ${{ inputs.preid }}`, after adding the pre* increments to the `version` options.

## Inputs of `npm-trusted-publish/prepare`

| Input | Default | Description |
|---|---|---|
| `increment` | required | `patch`, `minor`, `major`, `premajor`, `preminor`, `prepatch`, `prerelease` or `most-recent-tag` |
| `preid` | | Prerelease identifier for the pre* increments, such as `beta` or `rc`; empty gives versions such as `1.2.4-0` |
| `branch` | default branch | Release branch |
| `git-user-name` | `github-actions[bot]` | Author of the release commit and tag |
| `git-user-email` | address of `github-actions[bot]` | Email address of that author |
| `tested-commit` | | Full SHA of the commit your test job tested; fails unless the release is based on it |
| `npm-version` | `^11.15.0` | npm version to install globally; empty keeps the installed version |

Outputs: `version`, `tag`, `commit`, and `prerelease` (`true` or `false`).

## Inputs of `npm-trusted-publish`

| Input | Default | Description |
|---|---|---|
| `mode` | `stage` | `stage` or `publish` |
| `branch` | default branch | Release branch, the same as for `prepare` |
| `dist-tag` | | npm dist-tag to release under; empty means `latest`, and `next` for a prerelease |
| `npm-user` | | npm user or organization whose staged packages page the job summary links to |

Outputs: `version`, `tag`, `commit`, and

- `npm-outcome`: `staged`, `published`, `already-published`, `failed` or `skipped`;
- `push-outcome`: `pushed`, `already-pushed`, `failed`, `unknown` or `skipped`.

## Good to know

- Staging needs npm 11.15.0 or later and Node.js 22.14.0 or later.
- The package must be in the root of the repository; monorepos are not supported.
- Packages are published with public access and provenance, to `registry.npmjs.org`.
- npm scripts such as `version` and `prepublishOnly` are not run: build and test in your own steps.
- The provenance names the commit the workflow was started on, not the release commit.
  For `most-recent-tag` that can be a later commit than the one which is published, when the branch has moved on since.
- The workflow must be allowed to push to the release branch; keep branch protection in mind.

## Development

`test/run.sh` tests the scripts against local repositories, with a stub for npm; it needs Bash, Git, Node.js and npm.

## License

[MIT](LICENSE.txt)

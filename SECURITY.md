# Security Policy

## Supported Versions

Security fixes are released only for the latest version.
Please reproduce the issue with that version before reporting it.

## Scope

These actions run in a release job with the right to publish an npm package and to push to the repository.
Reports are in scope when the actions themselves can be made to:

- publish or stage content other than the checked out release commit;
- push to another branch or tag than the release branch and release tag;
- expose a token or credential;
- run commands controlled through their inputs or through repository content, such as `package.json` or `.npmrc`.

Out of scope:

- vulnerabilities in npm, the npm registry, GitHub or GitHub Actions themselves;
- the rest of the workflow which uses these actions, such as its triggers, permissions, or the install, build and test steps run in the same job;
- a repository or npm account which is already compromised.

## Reporting a Vulnerability

Please report suspected vulnerabilities privately through the project's
[GitHub Security page](https://github.com/Borewit/npm-trusted-publish/security), not in a public issue.
Include:

- the version of the action, and the workflow which uses it;
- a minimal reproduction, or a link to a workflow run which shows the behaviour;
- what an attacker controls, and the resulting impact.

Please verify AI-assisted or automated findings yourself before reporting them.

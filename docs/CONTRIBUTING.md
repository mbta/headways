# Contributing

Thanks for contributing to headways! Please also read our
[Code of Conduct](./CODE_OF_CONDUCT.md).

## Semantic commits

All commits and pull request titles in this repository must follow the [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) specification. This keeps history readable and makes it clear how each change affects the library's version.

### Types

| Type       | Use for                                                    |
| ---------- | ---------------------------------------------------------- |
| `feat`     | A new feature or public API addition                       |
| `fix`      | A bug fix                                                  |
| `docs`     | Documentation-only changes                                 |
| `style`    | Formatting changes that don't affect behavior              |
| `refactor` | Code changes that neither fix a bug nor add a feature      |
| `test`     | Adding or updating tests                                   |
| `build`    | Build system, dependencies, or CI configuration            |
| `chore`    | Other maintenance or build changes.                        |
| `revert`   | Reverting a previous commit                                |

### Breaking changes

Since this repository is consumed as a library, mark any change that breaks the public API by adding `!` after the type/scope.

### Examples

```
feat: add support for Green Line branches
fix(schedule): handle trips that cross midnight
docs: document installation from a git tag
build: pin GitHub Actions to commit SHAs
test: cover empty schedule input
```

## Pull Requests

- The PR title must follow the same Conventional Commits format, since it
  becomes the commit message when a PR is squash-merged.
- Fill out the [pull request template](../.github/pull_request_template.md),
- Make sure CI passes
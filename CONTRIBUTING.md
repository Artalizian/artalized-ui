# Contributing to Artalized UI

This repository holds the Artalized app. The platform it connects to (server, pipeline engine, CLI
and packs) has [its own repository](https://github.com/Artalized/artalized). Report a vulnerability
privately, as [SECURITY.md](SECURITY.md) describes, never in an issue.

## Submitting a change

1. Fork the repository.
2. Create a branch in your fork.
3. Make your change, with tests, and [run the checks](#building-and-testing).
4. Commit with `git commit -s`.
5. Open a pull request against `main`, with a title of the form `<type>(<scope>): <description>`.

Keep a pull request to one change: it is merged as one commit that carries its title.

The `-s` adds a `Signed-off-by` line with your name and email, which certifies the
[Developer Certificate of Origin](https://developercertificate.org): you wrote the change or may
submit it under the [Apache License 2.0](LICENSE). Every commit needs it; to add it afterwards, run
`git rebase --signoff origin/main`.

## Building and testing

You need the Flutter SDK (stable channel), and Python 3.12 with [uv](https://docs.astral.sh/uv/) for
the tool tests.

```bash
flutter pub get
flutter run -d linux               # run the app
scripts/check.sh --no-integration  # analysis, unit and widget tests, tool tests
scripts/check.sh                   # the same, plus the integration tests
```

GitHub runs all of these on every pull request. Google sign-in needs a Google OAuth client of your
own; see [Running locally](README.md#running-locally). [doc/test.md](doc/test.md) describes each check.

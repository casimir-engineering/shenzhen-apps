# Publishing app.shenzhen:friends-android

How Friends for Android is built and published for other developers (ADR 0031; the developers' guide is
[../README.md](../README.md)). Our own apps keep vendoring the library with `../tools/vendor.sh`.

## What is published

One Maven artifact, `app.shenzhen:friends-android:<version>`: the AAR (Kotlin half, facade, Compose entry points,
`libszfriends_android.so` for arm64-v8a and x86_64, the panel's page, the licences in `assets/friends-licenses`),
its sources jar, its POM (dependencies on Compose, coroutines, Coil; licences MIT and Apache-2.0) and Gradle module
metadata, each with its checksums.

The version is the helper build number from `apps/pdf/portable/Makefile` (MAC_VERSION 26.12.8, MAC_BUILD 13:
`26120813`). Every change to Friends raises MAC_BUILD before a release (`tools/check-friends-number.sh`), so one
version is one build; a published version is never replaced.

## Where

A static Maven repository on GitHub Pages: the repository `casimir-engineering/maven`, served at
`https://casimir-engineering.github.io/maven`. Anyone's Gradle reads it with no account or token, which GitHub
Packages does not allow (it asks for a token even for public packages), and it needs no new account, unlike Maven
Central (a verified namespace and signing key first, see below).

Once, before the first publish:

1. Create the public repository `casimir-engineering/maven` with one commit (a README is enough).
2. In its Settings › Pages, serve the `main` branch, folder `/`.

## Building locally (no publishing)

```sh
apps/pdf/portable/friends/android/tools/package.sh
```

Builds the native libraries (`core-rs/tools/android-so.sh arm64-v8a x86_64`), the panel, the notices and the AAR,
and writes the artifact into `apps/pdf/portable/build/friends/android/maven`. `--no-so-build` reuses the native
libraries already built; `--dirty` packages uncommitted changes as `<number>-dirty`, for trying only; `--repo <folder>`
writes elsewhere. The sample (`../sample`) builds against that folder by default:

```sh
cd apps/pdf/portable/friends/android/sample && ./gradlew :app:assembleDebug
```

## Publishing (when the owner says so)

```sh
apps/pdf/portable/friends/android/tools/publish.sh          # dry run: builds, shows what would be pushed
apps/pdf/portable/friends/android/tools/publish.sh --go     # pushes the new version to the Pages repository
```

It requires a clean checkout whose commit is on `origin/main`, a passing `tools/check-friends-number.sh`, and a
version not yet published. It clones the Pages repository, lets Gradle write the new version into it (which updates
`maven-metadata.xml`), and with `--go` commits and pushes. Pages serves it within a minute or two. Then raise the
version in the developers' guide and in the sample's `app/build.gradle.kts`.

## Later: Maven Central

To appear without the extra `maven(...)` line in people's builds, publish to Maven Central instead or as well. It
needs: a Central Portal account; a verified namespace (`app.shenzhen` needs a DNS TXT record on `shenzhen.app`;
`io.github.casimir-engineering` is verified through GitHub); a GPG key to sign every file; and a javadoc jar (an
empty one is accepted). The POM already carries the name, description, URL, licences, developer and SCM Central
asks for.

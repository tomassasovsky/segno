# Public test key

`public-test-key.p12` signs the test APK that CI builds. It is public on
purpose: the file is in the repository, and its password and alias are both
`public-test-key`. Anyone can sign an app with it, so the signature says
nothing about who built the app. Never sign a store release with it.

It is here because Android installs an update only when it is signed with the
same key as the app it replaces. A runner's debug key is new on every run, and
going from one to another means an uninstall, which deletes the songs, the
takes and the pairing.

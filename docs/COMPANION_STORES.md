# The companion app in the stores

What the owner does to put the app on Google Play, and later on the App Store,
and how the songs on the tablet stay. Nothing here has been done yet. An agent
can run the commands, but the owner makes the key, types its password and signs
in to the stores.

- [Make the private key](#make-the-private-key)
- [Keep a copy of it](#keep-a-copy-of-it)
- [Build the app for Google Play](#build-the-app-for-google-play)
- [Give Google the same key](#give-google-the-same-key)
- [Keep the songs on the tablet](#keep-the-songs-on-the-tablet)
- [What Apple needs](#what-apple-needs)

## Make the private key

Android installs an update only when it is signed with the same key as the app
it replaces. The store app needs a key that nobody else has. The apps from
GitHub keep the public test key.

Once, on the Mac:

```bash
mkdir -p ~/segno-keys
```

```bash
keytool -genkeypair -keystore ~/segno-keys/segno-store.jks -alias segno -keyalg RSA -keysize 4096 -validity 10000
```

It asks for a new password, then for a name and a place. Answer the last
question with `yes`. The name can be read in every copy of the app.

Then make the file `~/segno-keys/store.properties` with these four lines. The
password is the same in both.

```properties
storeFile=/Users/<you>/segno-keys/segno-store.jks
storePassword=<the password>
keyAlias=segno
keyPassword=<the password>
```

Neither file may go into the repository, a chat or an email.

## Keep a copy of it

Do this before the first upload.

1. Put `segno-store.jks` in the password manager as an attachment, with its
   password in the same entry.
2. Put a second copy of the file on a USB drive that stays at home.
3. Open the copy on the drive once, to know that the file and the password are
   right. It has to show one entry called `segno`:

   ```bash
   keytool -list -keystore /Volumes/<the drive>/segno-store.jks
   ```

## Build the app for Google Play

```bash
cd apps/companion && SEGNO_STORE_KEY=~/segno-keys/store.properties flutter build appbundle --release --flavor production -t lib/main_production.dart
```

The file is `build/app/outputs/bundle/productionRelease/app-production-release.aab`.

The build stops and says why when `SEGNO_STORE_KEY` is missing, when it names
no file, and when the key is the public test key. A plain `flutter build apk`
without it still makes the test app.

## Give Google the same key

Google signs what people install, and by default it makes its own key for that.
**Choose your own key instead, before the first release goes out**, also when
that is only the closed test. The songs on the tablet can stay only if the
store app has this key.

In Play Console, on the app's page for Play app signing, choose **Change key**
and the option to provide a copy of your own key. The page gives a tool and its
command. It encrypts the key, and you upload the result. Google's page about it:
[Use Play App Signing](https://support.google.com/googleplay/android-developer/answer/9842756).

Google advises a second key for the uploads. One key works too, and there is
one thing less to lose.

## Keep the songs on the tablet

The app cannot save its songs to a file, send them or open them from one. They
are in its private storage, Android's backup does not take them, and removing
the app deletes them. **So do not remove the app from the tablet.**

It is not needed. An app can carry a note, signed with the old key, that says
which key follows it. One in-between app with that note goes over the test app
and keeps everything in it. The store app then goes over the in-between app.

This was tried on an Android 16 emulator, with a song in the test app and
another key in place of the private one: the song was there after both steps.
Without the in-between app Android refused the new key, and the song stayed as
well. An install through Google Play itself has not been tried. The tablet needs
Android 9 or later.

With the tablet on a cable, from the repository root:

1. Build the app with the private key:

   ```bash
   (cd apps/companion && SEGNO_STORE_KEY=~/segno-keys/store.properties flutter build apk --release --flavor production -t lib/main_production.dart)
   ```

2. Write the note. It asks for the password of the private key. Leave the
   options as they are: without the third, Android refuses the app, and with
   `--set-rollback true` anyone could replace it with one signed by the public
   key.

   ```bash
   ~/Library/Android/sdk/build-tools/36.0.0/apksigner rotate --out ~/segno-keys/lineage --old-signer --ks apps/companion/android/public-test-key/public-test-key.p12 --ks-key-alias public-test-key --ks-pass pass:public-test-key --set-installed-data true --set-shared-uid false --set-permission true --set-rollback false --set-auth false --new-signer --ks ~/segno-keys/segno-store.jks --ks-key-alias segno
   ```

3. Sign the in-between app with both keys:

   ```bash
   ~/Library/Android/sdk/build-tools/36.0.0/apksigner sign --out ~/segno-keys/in-between.apk --lineage ~/segno-keys/lineage --rotation-min-sdk-version 28 --ks apps/companion/android/public-test-key/public-test-key.p12 --ks-key-alias public-test-key --ks-pass pass:public-test-key --next-signer --ks ~/segno-keys/segno-store.jks --ks-key-alias segno apps/companion/build/app/outputs/flutter-apk/app-production-release.apk
   ```

4. Put it on the tablet, open it and look at the songs:

   ```bash
   adb install -r ~/segno-keys/in-between.apk
   ```

5. Install the app from Google Play. Its version number has to be higher than
   that of the in-between app, or Play offers no update.

If a step is refused, stop there. A refused install changes nothing, and the
songs are still in the app. From step 4 on, the test apps from GitHub no longer
install on that tablet.

## What Apple needs

An iPhone or iPad cannot install the app from a file, so nobody can try it
before this is done.

1. **A device.** The simulator has no real Wi-Fi question, no speaker switch
   and no Bluetooth. An iPhone or iPad on iOS 15 or later is enough. With only
   a free Apple account, the app runs on your own device for seven days at a
   time ([COMPANION.md](COMPANION.md#build-it-for-ios)).
2. **The paid account.** The
   [Apple Developer Program](https://developer.apple.com/programs/enroll/)
   costs 99 USD a year. It needs an Apple account with two-factor
   authentication and your legal name, which the App Store shows as the seller.
3. **Xcode's iOS platform**, a download of several GB: Xcode, **Settings**,
   **Components**. Apple takes only apps built with Xcode 26 or later.
4. **TestFlight**, Apple's app for test versions. Up to 100 people of your own
   team can try a version at once. Up to 10,000 others can after Apple has
   reviewed the first one. A version works for 90 days.

Making the certificate and the profile comes with the paid account. Xcode does
both when you choose your team under **Signing & Capabilities**.

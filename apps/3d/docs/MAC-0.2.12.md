# Shenzhen 3D 0.2.12

- Ray tracing on Android: moving the view no longer freezes the app.
- Friends (Beta): a file you sent no longer stays on "still sending" after it arrived.
- Friends (Beta): Download here starts at once, and Bluetooth helps a slow copy.

## New in this version

### Ray tracing

- **Moving the view no longer freezes the app on Android.** After a ray-traced view, moving the model made the renderer prepare itself again, which on some Android tablets froze Shenzhen 3D for up to 20 seconds and showed "isn't responding". It now keeps what it prepared and goes on at once.

### Friends (Beta)

- **Sent files finish.** A file you sent no longer stays on "still sending" or "Waiting for … to accept" after it arrived, for example when the connection dropped just as it finished or when your friend uses Friends on more than one device. Files sent in the last month that show this finish the next time you connect with that friend, once they have updated too.
- **Download here starts at once**, also in a conversation with many files, and its bar moves as the bytes arrive, even over a slow connection.
- **Bluetooth helps a slow copy.** When Download here or Get again runs over a slow internet connection and the other device is nearby, Bluetooth now carries part of the file too.
- **Download here and Get again** stay dimmed after you press them until the copy shows on the card, so a second press sends nothing. If the copy can't start, for example for lack of space, the card says why, instead of a notice at the top of the panel, and you can press again.
- **Get again** from a friend who uses Friends on more than one device no longer says the file is gone while one of their devices still has it.
- **Cards follow your files.** A file's card updates by itself when the file is moved, deleted, edited or put back. A file you received and then edited stays here instead of saying "Moved or deleted", and a file you sent to You and then edited says "Changed since you sent it" and still opens. On a Mac, cards also follow files you move in Finder.
- **You names your other device.** In You, with one other computer or phone, lines name it: "Here and on Studio Mac", "Waiting for Studio Mac". With more, they say "your other computers and phones", or "your other devices" on a phone. A message or file that came from that device no longer shows "Waiting for" it.
- **Every way a friend is reachable.** The line under a friend's name, and under your other computers, now names every way they can be reached right now, for example "Nearby, on your network and over Bluetooth".
- **Faster over the internet.** Files sent over the internet to a friend far away, or on a connection that loses some data, now move several times faster, and a message sent during a transfer no longer waits behind it.
- **No more reconnecting over and over.** A device no longer keeps reconnecting, many times a second, to a friend who uses Friends on more than one device.
- **On Android**, other devices now keep seeing a phone or tablet over Bluetooth, where some stopped being seen a moment after Shenzhen 3D started, and on some phones a Bluetooth connection to a Mac no longer drops after 40 seconds.
- **On a Mac**, when you and a friend are connected to the same VPN, Friends now connects in a few seconds instead of about 40.

## Updating

- **Mac, Windows, Linux and Android.** Shenzhen 3D finds this update by itself and asks before installing it. With the Linux `.deb` or `.rpm`, it tells you the update is out and **Download** gets it for you to install.
- **iPhone and iPad.** Shenzhen 3D tells you when a new version is out. It installs only on the iPhones and iPads registered for testing.

## Downloads

- **Mac** (Apple Silicon, macOS 13 or later): `Shenzhen-3D-0.2.12-Apple-Silicon.dmg`. Open it and drag Shenzhen 3D into Applications.
- **Windows** (x64): `Shenzhen-3D-0.2.12-Windows-x64-Setup.exe`, or the `.msi`. They are not signed, so Windows may warn you before it installs them.
- **Linux** (ARM64): the `.AppImage`, `.deb` or `.rpm`.
- **Android** (ARM64): `shenzhen-3d-0.2.12-android-arm64-development.apk` installs directly; Android asks you to allow apps from this source first. The `.aab` is for publishing to a store and is not signed.
- **iPhone and iPad**: `shenzhen-3d-0.2.12-ios-registered-devices.ipa` installs only on the devices registered for testing. `shenzhen-3d-0.2.12-ios-arm64-simulator.tar.gz` runs in Xcode's iOS Simulator.
- **Browser**: unzip `shenzhen-3d-0.2.12-web.zip` and serve the folder over HTTP or HTTPS.

Friends (Beta) is in every version except the browser one.

`SHA256SUMS.txt` lists the SHA-256 of every file here.

Shenzhen 3D is free software, under the GNU General Public License version 3 or later.

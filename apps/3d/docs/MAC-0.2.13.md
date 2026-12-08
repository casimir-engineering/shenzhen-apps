# Shenzhen 3D 0.2.13

- Friends (Beta): a file now moves over every connection to the other device at once, and goes on when one drops.
- Friends (Beta): on Android phones, mobile data can carry a file beside Wi-Fi.
- Friends (Beta): sharing a file from another app no longer closes Shenzhen 3D on Android.

## New in this version

### Friends (Beta)

- **Every connection at once.** When a friend or your other device is on the same network and also reachable over the internet, a file now moves over both at the same time instead of picking one. If one connection drops, for example when you leave the Wi-Fi network, the file goes on over the others without starting again.
- **See how you're connected.** Icons on the right of a conversation's header and of your other devices in You show each way the other device is reached right now: your network, the internet, Bluetooth. An icon is coloured while that connection carries data and grey while it waits, and a shield shows when it goes through a VPN.
- **Accept on your phone.** When a friend's file shows on your phone because it reached your computer first, Accept now works there too, and the file comes to your phone.
- **Use mobile data.** On Android phones, Settings has a new switch, Use mobile data, on by default. While a file moves, mobile data carries part of it beside Wi-Fi. Turn it off and Friends uses only Wi-Fi.
- **Sharing from another app on Android** no longer closes Shenzhen 3D when that app hands over a file Shenzhen 3D isn't allowed to read. Such a file is left out, and if none is left a message says it couldn't be opened, so it wasn't sent.
- **Quiet notifications on Android.** Friends' notifications no longer play a sound or vibrate. To hear them again, choose a sound for Messages, Files or Requests in Android's notification settings for Shenzhen 3D. Settings you made for these notifications before start over once.
- **On Windows**, the installer asks once more to let Friends through the firewall, this time for its faster connections. Allowing it lets Friends use them; if you don't, Friends works as before.

## Updating

- **Mac, Windows, Linux and Android.** Shenzhen 3D finds this update by itself and asks before installing it. With the Linux `.deb` or `.rpm`, it tells you the update is out and **Download** gets it for you to install.
- **iPhone and iPad.** Shenzhen 3D tells you when a new version is out. It installs only on the iPhones and iPads registered for testing.

## Downloads

- **Mac** (Apple Silicon, macOS 13 or later): `Shenzhen-3D-0.2.13-Apple-Silicon.dmg`. Open it and drag Shenzhen 3D into Applications.
- **Windows** (x64): `Shenzhen-3D-0.2.13-Windows-x64-Setup.exe`, or the `.msi`. They are not signed, so Windows may warn you before it installs them.
- **Linux** (ARM64): the `.AppImage`, `.deb` or `.rpm`.
- **Android** (ARM64): `shenzhen-3d-0.2.13-android-arm64-development.apk` installs directly; Android asks you to allow apps from this source first. The `.aab` is for publishing to a store and is not signed.
- **iPhone and iPad**: `shenzhen-3d-0.2.13-ios-registered-devices.ipa` installs only on the devices registered for testing. `shenzhen-3d-0.2.13-ios-arm64-simulator.tar.gz` runs in Xcode's iOS Simulator.
- **Browser**: unzip `shenzhen-3d-0.2.13-web.zip` and serve the folder over HTTP or HTTPS.

On this page, you'll find a detailed FAQ covering various topics related to EeveeSpotify, answers to common questions, and more.

# Versions and Support

If you are jailbroken, install the latest .deb from the [releases page](https://github.com/zbzxbg/EeveeSpotifyEvolved), along with the latest Spotify from the App Store. After installation, open the EeveeSpotify settings (accessible from your Spotify profile settings) and reset data so it will properly patch Premium features.

For non-jailbroken devices, add the [side-load source](https://zbzxbg.github.io/EeveeSpotifyEvolved-AltSource/) to AltStore, SideStore or Sideloadly, or open the IPA from that source in TrollStore. Two builds are served there:

- **`.ipa` (no patch)** — right for TrollStore and LiveContainer.
- **`-patched.ipa`** — right for anything a certificate re-signs, paid or free. Without the shim a re-signed build can lose the keychain group Spotify hardcodes, and then the login does not survive a relaunch.

EeveeSpotify only supports iOS and iPadOS and is not planned to be supported on other platforms. You can sideload the iPadOS version on an Apple Silicon Mac, though.

New versions are released when compatible Spotify updates become available. Check the [releases page](https://github.com/zbzxbg/EeveeSpotifyEvolved) for the latest builds.

## CarPlay, Siri and Dynamic Island/Lockscreen

To use CarPlay, you need to either install the tweak on a jailbroken device, use TrollStore, or have a paid certificate with a CarPlay entitlement.

To use Siri, you need to either install the tweak on a jailbroken device, use TrollStore, or have a paid certificate with a Siri entitlement.

If you're using a paid certificate, to navigate to a song from the lock screen, control center, or Dynamic Island, and to use Spatial Audio or Siri, change the app and bundle identifiers to match your provisioning profile.

# Feature Requests

This project accepts new feature requests (so you don't need to pay for this), but features will be added at the project's discretion.

Note that many Premium features are server-sided and will never work without a Premium subscription (e.g., lossless audio, offline downloads).

# Troubleshooting & Issues

## Accessing Settings

EeveeSpotify settings can be accessed from within the Spotify app:
1. Open Spotify
2. Tap your profile icon (top right)
3. Scroll down to find "EeveeSpotify" in the settings list
4. Tap to access all tweak settings

## Something Went Wrong

If you're unable to sign in and see an error, try these solutions:
1. Clear Spotify app data
2. Reinstall the app
3. Check your internet connection
4. If using a VPN, try disconnecting/reconnecting

## Now Playing Looks Wrong, or Shows a Stale Card

Leave the Now Playing page and enter it again — our layers are rebuilt when the page appears. This only applies while "Hide Spotify song Now Playing modules" is off.

## A Switch Does Nothing

Force-quit Spotify once. Most hooks are installed at launch, so a switch you just changed applies the next time the app starts.

## Lyrics Not Showing Up

If you see the "Couldn't load the lyrics for this song" message and no lyrics load:
1. Open EeveeSpotify settings
2. Go to the Lyrics section
3. Try changing the lyrics source
4. If that doesn't help, go to the Patching section and enable "Overwrite Configuration"
5. Reset data within the EeveeSpotify settings

If a single song has no lyrics while the others do, open Settings → Lyrics → Lyrics sources & behaviour → Lyrics Source Order and check that a source which carries it is enabled. Auto Select asks the sources in order and skips any that return nothing, so one gap never blocks the others.

## Premium Not Working

If all tracks are skipped, a song stops as soon as you play it, songs play in a random order, you see the "You discovered a Premium feature" popup when trying to play a song, or you encounter other restrictions:

**Region Issue**: You can only use Spotify abroad for 14 days. The solution:
1. Connect to a VPN server in any country
2. Change your region at accounts.spotify.com
3. Sign out of Spotify
4. Log back into Spotify with the VPN still enabled

This issue is solely related to your account region. Do not enable "Overwrite Configuration" unless you've also tried the region fix. If your region is already correct, still try connecting to a VPN, changing your region to somewhere else, signing out, and then logging back into the Spotify app.

## Downloading and lossless audio

Neither is supported, and neither will be. Offline downloads need a Premium offline entitlement plus the per-track keys Spotify's servers hand out per account — faking the account attributes only lights up buttons the backend still refuses. Lossless audio is gated the same way. Carrying those patches would mean a fork drifting far enough from upstream that it can't keep up, and legal exposure this project is not taking. If you consider either essential, look at [EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) or [Taurus](https://github.com/samj-exe/taurus). Questions and pull requests about them are closed without a reply.

You may see a "Download local playlist" option. This is specifically for downloading playlists that contain only local tracks from your PC within a Wi-Fi network.

## Spotify Connect

When using Spotify Connect, you may encounter ads, be unable to skip tracks, and experience other limitations. The music is streamed directly from Spotify's cloud to the connected device, while your phone acts only as a remote control. This is beyond EeveeSpotify's control. If you want to avoid these limitations, use Bluetooth instead.

## Ads on Homescreen

You may see ads on the home screen. This is a known issue and will not be fixed, as it is a real challenge to patch these server-sided ads.

## Ads in Podcasts

You may see ads in podcasts. This is Spotify's default behavior, even on Premium accounts. This won't be fixed - just skip the ads manually.
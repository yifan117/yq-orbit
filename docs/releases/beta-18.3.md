# Orbit 0.2.8 Beta 18.3

Build 37 · Apple silicon · macOS 14 or later

### Audio playback

This patch fixes an echo that could occur when Orbit and SoundSource processed the same audio, including when you started playback directly in Spotify.

Orbit now pauses its mixer while SoundSource is running. You can still control playback, select devices and adjust hardware volume.

### Choose which mixer runs

On macOS 14.4 or later, open **App volume → Options** in Orbit Utilities and turn on **Prefer Orbit over SoundSource**. This option is off by default. Orbit asks SoundSource to quit and waits for it to close before processing audio.

If Orbit closed SoundSource, it reopens it when you turn off this option, disable the mixer or quit Orbit Utilities. Check the active mixer's volume and mute settings before resuming playback.

### Update

Choose **Orbit → Check for Updates…**, [download the disk image](https://getorbitmac.com/#install) or run `brew upgrade --cask yifan117/tap/orbit`.

# Roadmap

## Known gaps

Handled in code, never tried on hardware:

- **Lid closed, no Touch ID keyboard.** Should say "Touch ID unavailable" and release nothing (exit 3).
- **Touch ID locked after too many failed touches.** Same, until the Mac is unlocked with its password.
- **A fingerprint added or removed.** The key should stop working (exit 4), and the caller has to seal again.
- **VoiceOver on an error.** The error shows for 4 seconds; it may close before it has been read out.
- **A Mac with no Touch ID.** Nothing can be approved. There is no password fallback, by choice.

VoiceOver is not told when the countdown ends and the sensor starts working.

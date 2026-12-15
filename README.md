# Inovara Vending

Android kiosk for the Inovara juice machines.

Customer copy and colors come from the machine screen record in the API. Fixed UI strings live in `assets/l10n/ar.json` and `assets/l10n/en.json`. Local machine defaults are in `assets/machine_config.example.json`.

See [SAAS.md](SAAS.md) for how the API, dashboard, and tablet fit together.

```bash
flutter test
flutter build apk --release
```

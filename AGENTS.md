# Inovara Vending — project structure

A Flutter kiosk (Arabic/English) for the Inovara juice machines. One Android
tablet, one process, talking to the juice controller and the bill reader over
serial, and to the Laravel API when the machine is joined. This file is the
guide for people and for AI coding tools.

The customer app, the dashboard, and the API are three repos. This one is only
the tablet. How they join is in `SAAS.md`.

## Before you push

```sh
flutter test
flutter analyze
```

A release APK is a separate step. `flutter clean` first, then confirm
`libapp.so` contains only the version in `lib/core/config/app_version.dart`.
One file in `dist/`. Signing is `CN=Inovara Vending`, `O=Inovara`, `C=EG`,
package `com.inovara.vending`.

## Layers

Four folders under `lib/`: `core/`, `features/`, `app/`, plus `main.dart`.
A file may import its own rank and anything below it, never above.

| rank | folder | what lives there |
| --- | --- | --- |
| 0 | `core/config/` | the version string baked into the APK |
| 1 | `core/localization/` | `KioskStrings` and `KioskText`. They read `assets/l10n` |
| 2 | `features/*/domain/` | pure Dart: the Orange frame codec. No Flutter, no HTTP, no ports |
| 3 | `features/*/data/` | serial port, cash reader, Paymob, cloud session, screen files |
| 4 | `features/*/presentation/` | the shop, the pay screen, the service screen |
| 5 | `app/` | `InovaraVendingApp`. The only place that owns the `MaterialApp` |
| 6 | `main.dart` | start: certificate, strings, immersive mode, `runApp` |

Rules the ranks cannot express:

- `domain/` imports nothing from this project except other `domain/` files;
- `data/` may import `domain/` and `core/`. It does not import `presentation/`;
- a screen may import the data it drives. There is no service locator;
- only `features/cloud/data/` opens HTTP. The certificate pin lives in
  `trusted_http.dart`. Do not turn TLS checks off;
- the juice port is `ttyS3`. Cash never opens it. Cash defaults to `ttyS4`
  at 9600, MODBUS.

## Where a file goes

- **`core/config/`** — changes when the build itself changes (`kioskVersion`).
  Prices, ports, and Paymob keys are not config: they come from
  `assets/machine_config.json` and then from the API.
- **`core/localization/`** — fixed UI strings. Customer copy that an operator
  edits (headlines, payment words, colors) lives on the machine screen record
  and is read through `KioskScreen`, not through these JSON files.
- **`features/machine/domain/`** — Orange frames and CRC. A rule about a frame
  is a method here, not arithmetic in a widget.
- **`features/machine/data/`** — `SerialLink`. Opens the port, sends frames,
  parses replies.
- **`features/payment/data/`** — cash protocol, Paymob checkout, the free-mode
  flag, and the settings the tablet remembers.
- **`features/cloud/data/`** — join, heartbeat, sales, the device config save,
  and downloaded screen images.
- **`features/shop/presentation/`** — splash, sleep, cup choice, waiting, done.
- **`features/payment/presentation/`** — cash and QR.
- **`features/service/presentation/`** — the technician screen: customer
  settings, free mode, port tests, cloud join.

Something moves into `core/` only when a second feature already needs it.

## Customer screen

Colors and words the customer sees come from the machine screen record
(`KioskScreen`). A new customer color is a field on that record, with a light
value that stays readable on the photo. The service screen is a fixed light
page for the technician. Do not theme it from the customer palette.

`KioskScreen.tx` is the operator's text. `KioskText` is the fallback when the
record has no line yet. Templates: price `{amount}`, cups `{count}`.

## Screens

`main.dart` hides the system bars. Customer screens are full-bleed photos, so
they do not wrap the body in `SafeArea`. The service screen is a `ListView`
with its own padding so the last row clears the home indicator.

The shop is one `HomePage` and a `KioskStep` enum (splash, sleep, shop,
payment, waiting, done). It is not a route table: the tablet never leaves
this process, and a step change must keep the serial port open.

## What this app does not use

No `flutter_bloc`, no `get_it`, no `go_router`, no code generation. Three
screens own their state because each one holds a hardware stream (serial
frames, cash bytes, or a one-shot vend). A new screen that needs its own
request still gets its own state object. It does not reach into another
screen's private fields.

## Flavors

There is one entrypoint. The API address is the machine setting
`apiBaseUrl`, not a compile-time flavor. Production default is
`https://vending-api.inovara.net/api/v1/device`.

## Known gaps

- **Prices are still applied on the tablet** from `priceEgp` and `cupPrices`.
  The API stores them; the tablet multiplies and shows them.
- **Cash enable is best-effort.** The board is MODBUS on `ttyS4`. Which
  register carries the note value is still confirmed from a live frame.
- **Screens call data sources directly.** There is no use-case class between
  `PayPage` and `CashReader`. Add one when a second screen needs the same
  action, not before.
- **`HomePage` is still one file.** The steps are private methods. Split a
  step out when it changes on its own.

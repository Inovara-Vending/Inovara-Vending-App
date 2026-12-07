# Inovara Vending SaaS — local runbook

Three pieces live under Own Products:

| Path | Role | GitHub |
|------|------|--------|
| `../inovara_vending_api` | Laravel API | https://github.com/omarhenidi/inovara-vending-api |
| `../inovara_vending_dashboard` | React Admin/Client UI | https://github.com/omarhenidi/inovara-vending-dashboard |
| `./` (this repo — Flutter project at root) | Flutter kiosk | https://github.com/omarhenidi/Inovara-Vending-App |

## 1) API

```bash
cd "../inovara_vending_api"
php artisan migrate:fresh --seed
php artisan serve --host=127.0.0.1 --port=8000
```

## 2) Dashboard

```bash
cd "../inovara_vending_dashboard"
npm run dev
```

- Admin: `admin@inovara.net` / `password`
- Client: `client@moneshgo.test` / `password`

## 3) Kiosk join

On the tablet (service screen, long-press status chip):

1. API base URL → `http://<your-lan-ip>:8000/api/v1/device`
2. Username `machine_demo` / password `machine123`
3. Tap **Join cloud**

After join:

- Heartbeat every ~45s marks the machine online in the dashboard
- Completed cash/QR sales upload to `/device/sales` and appear under that machine

## Seed machine

- Org: Monesh Go Demo
- Machine code: `MG-DEMO-001`
- Join user: `machine_demo` / `machine123`

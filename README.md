# ai-vps

Личный VPN против блокировок РКН + fail-closed kill switch. Один пользователь, Windows, без панели.

## Документы

1. [01-razmyshleniya.md](01-razmyshleniya.md) — анализ выбора: протоколы, локация, хостер, тариф.
2. [02-vyvody.md](02-vyvody.md) — исходный план v1 (для истории).
3. [03-resheniya.md](03-resheniya.md) — **актуальное состояние**: все ключевые решения и почему именно так.

## Состав

- `server/` — установка сервера (Xray: VLESS+REALITY+XHTTP на 443) и hardening SSH.
- `client/` — конфиг и скрипты Windows-клиента: сторож hosts-блокировки, ручной TUN, кнопки VPN-ON / VPN-FIX / VPN-STATUS.

Секретов в репозитории нет. Коммиты — от имени `SvvineMind <svvinemind@gmail.com>`.

# ai-vps

Личный VPN против блокировок РКН + fail-closed kill switch. Один пользователь, Windows, без панели.

## Документация (`docs/`)

0. [00-itog.md](docs/00-itog.md) — **итоговая выжимка**: хостинг, страна, протокол, роутинг, главные приколы.
1. [01-razmyshleniya.md](docs/01-razmyshleniya.md) — анализ выбора: протоколы, локация, хостер, тариф.
2. [02-vyvody.md](docs/02-vyvody.md) — исходный план v1 (для истории).
3. [03-resheniya.md](docs/03-resheniya.md) — **актуальное состояние**: все ключевые решения и почему именно так.
4. [04-kod.md](docs/04-kod.md) — подробный разбор кода по файлам.
5. [05-ghrabli.md](docs/05-ghrabli.md) — каталог багов и правил: симптом → причина → фикс → правило.

## Состав

- `server/` — установка сервера (Xray: VLESS+REALITY+XHTTP на 443) и hardening SSH.
- `client/` — конфиг и скрипты Windows-клиента: сторож hosts-блокировки, ручной TUN, кнопки VPN-ON / VPN-FIX / VPN-STATUS.
- `AGENTS.md` — сводка для ассистентов (короткая версия правил и состояния).

Секретов в репозитории нет. Коммиты — от имени `SvvineMind <svvinemind@gmail.com>`.

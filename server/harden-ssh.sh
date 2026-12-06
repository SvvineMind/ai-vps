#!/usr/bin/env bash
# harden-ssh.sh — оставляет на сервере вход по SSH только по ключу.
#
# Запускать ТОЛЬКО когда вход по ключу уже проверен (этим ключом выполнен вход
# хотя бы раз), иначе доступ потеряется и останется только консоль в панели Aeza.
#
#   bash harden-ssh.sh
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Запускать от root" >&2; exit 1; }
[[ -s /root/.ssh/authorized_keys ]] || { echo "В /root/.ssh/authorized_keys нет ключей — отказ." >&2; exit 1; }
grep -EqE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d' /etc/ssh/sshd_config \
    || { echo "В /etc/ssh/sshd_config не подключён каталог sshd_config.d — править вручную." >&2; exit 1; }

# 00-: sshd применяет первое встреченное значение, поэтому файл должен идти раньше
# остальных в sshd_config.d (например, раньше 50-cloud-init.conf с PasswordAuthentication yes)
cat > /etc/ssh/sshd_config.d/00-key-only.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF

sshd -t
systemctl reload ssh 2>/dev/null || systemctl restart ssh
sleep 1

echo "--- теперь действует: ---"
sshd -T | grep -Ei '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin) '

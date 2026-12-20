# GhostBox SSH hardening (drop-in under /etc/ssh/sshd_config.d/90-svp-hardening.conf)
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PermitRootLogin prohibit-password
PubkeyAuthentication yes
MaxAuthTries 3
AllowAgentForwarding no
X11Forwarding no

# Restricted panel management identity (read-only status + per-device pause/resume only)
Match Address @WG_PANEL_HOST@
    AuthorizedKeysFile /etc/ssh/svp-panel.keys
    ForceCommand /usr/local/sbin/svp-panel
    PermitTTY no
    AllowTcpForwarding no
    X11Forwarding no
    AllowAgentForwarding no
    MaxSessions 2
Match all

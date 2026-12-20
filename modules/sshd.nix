{ config, pkgs, lib, ... }:

# Key-only OpenSSH server for non-NixOS Linux, installed as a root unit through
# my.systemSetup (Ubuntu's openssh-server is not installed; nothing comes from apt).
# Main use: tunnel to localhost-only services, e.g.
#   ssh -N -L 7681:localhost:7681 <user>@<host>   then open http://localhost:7681
let
  cfg = config.my.sshd;
  user = config.home.username;
  openssh = pkgs.openssh;
  stateDir = "/var/lib/hm-sshd";

  authorizedKeys = pkgs.writeText "hm-sshd-authorized-keys"
    (lib.concatMapStrings (k: "${k}\n") cfg.authorizedKeys);

  # Only post-quantum hybrid (ML-DSA-44 + Ed25519) or large RSA keys, for both
  # host and client keys. SHA-1 "ssh-rsa" signatures are not accepted.
  keyAlgs = "ssh-mldsa44-ed25519,rsa-sha2-512,rsa-sha2-256";
  allowedKeyTypes = [ "ssh-mldsa44-ed25519" "ssh-rsa" ];

  sshdConfig = pkgs.writeText "hm-sshd_config" ''
    Port ${toString cfg.port}
    HostKey ${stateDir}/ssh_host_mldsa44_ed25519_key
    HostKey ${stateDir}/ssh_host_rsa_key
    PidFile /run/hm-sshd.pid

    # Keys: PQC hybrid preferred, RSA >= ${toString cfg.minRsaBits} bits as fallback.
    HostKeyAlgorithms ${keyAlgs}
    PubkeyAcceptedAlgorithms ${keyAlgs}
    CASignatureAlgorithms ${keyAlgs}
    RequiredRSASize ${toString cfg.minRsaBits}

    # Session crypto: post-quantum hybrid key exchange only.
    KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
    Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com
    MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com

    # Keys only. Keys declared in Nix (store file, root-owned) or ~/.ssh/authorized_keys.
    AuthorizedKeysFile ${authorizedKeys} .ssh/authorized_keys
    AuthenticationMethods publickey
    PubkeyAuthentication yes
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    PermitEmptyPasswords no
    # Nix's PAM has no /etc/pam.d/sshd on Ubuntu; key auth doesn't need it.
    UsePAM no

    PermitRootLogin no
    AllowUsers ${user}
    StrictModes yes
    MaxAuthTries 3
    MaxStartups 10:30:60
    LoginGraceTime 20

    # Local (-L) forwards only: no exposing ports outward, no agent/X11/tun.
    AllowTcpForwarding local
    GatewayPorts no
    PermitTunnel no
    AllowAgentForwarding no
    AllowStreamLocalForwarding no
    X11Forwarding no

    ClientAliveInterval 60
    ClientAliveCountMax 3
    Subsystem sftp ${openssh}/libexec/sftp-server
  '';

  prepare = pkgs.writeShellScript "hm-sshd-prepare" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.coreutils openssh ]}:/usr/sbin:/usr/bin:/sbin:/bin
    # Privilege-separation user and chroot dir that Nix's sshd is compiled to expect.
    getent passwd sshd >/dev/null || \
      useradd --system --no-create-home --home-dir /var/empty --shell /usr/sbin/nologin sshd
    install -d -m 755 -o root -g root /var/empty
    install -d -m 700 -o root -g root ${stateDir}
    [ -f ${stateDir}/ssh_host_mldsa44_ed25519_key ] || \
      ssh-keygen -q -t mldsa44-ed25519 -N "" -C "hm-sshd@$(hostname)" -f ${stateDir}/ssh_host_mldsa44_ed25519_key
    [ -f ${stateDir}/ssh_host_rsa_key ] || \
      ssh-keygen -q -t rsa -b ${toString cfg.minRsaBits} -N "" -C "hm-sshd@$(hostname)" -f ${stateDir}/ssh_host_rsa_key
    sshd -t -f ${sshdConfig}
  '';
in
{
  options.my.sshd = {
    enable = lib.mkEnableOption "key-only OpenSSH server (root unit via my.systemSetup)";
    port = lib.mkOption {
      type = lib.types.port;
      default = 22;
      description = "Port sshd listens on.";
    };
    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "ssh-mldsa44-ed25519 AAAA... laptop" ];
      description = ''
        Public keys allowed to log in (in addition to ~/.ssh/authorized_keys).
        Must be ssh-mldsa44-ed25519 (preferred) or ssh-rsa of at least minRsaBits.
      '';
    };
    minRsaBits = lib.mkOption {
      type = lib.types.ints.between 3072 16384;
      default = 4096;
      description = "Smallest RSA key (host or client) sshd accepts.";
    };
  };

  # Linux only: on macOS this module is a no-op (use System Settings > Remote Login there).
  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isLinux) {
    assertions = map (k: {
      assertion = lib.elem (lib.head (lib.splitString " " k)) allowedKeyTypes;
      message = "my.sshd.authorizedKeys: only ssh-mldsa44-ed25519 or ssh-rsa keys are allowed, got: ${k}";
    }) cfg.authorizedKeys;

    # Open the port if ufw is in use (idempotent; `limit` rate-limits brute force).
    my.systemSetup.extraSteps."50-sshd-firewall" = ''
      if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
        ufw limit ${toString cfg.port}/tcp comment hm-sshd
      fi
    '';

    my.systemSetup.units."hm-sshd.service" = pkgs.writeText "hm-sshd.service" ''
      [Unit]
      Description=OpenSSH server (key-only, from Nix)
      After=network.target

      [Service]
      ExecStartPre=${prepare}
      ExecStart=${openssh}/bin/sshd -D -f ${sshdConfig}
      ExecReload=${pkgs.coreutils}/bin/kill -HUP $MAINPID
      KillMode=process
      Restart=on-failure
      RestartSec=5s

      [Install]
      WantedBy=multi-user.target
    '';
  };
}

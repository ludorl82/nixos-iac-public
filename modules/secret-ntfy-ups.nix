# The ntfy token of the power alerts (ntfy user for the UPS events, write-only
# to `alerts`), shared by ups-cp-1, ups-client, nas-wake and rack-wake.
# Encrypted in the repo for the six hosts that import one of them; agenix
# decrypts it at activation with the host's SSH key (secrets/secrets.nix).
#
# Owned by nutmon: upsmon runs its NOTIFYCMD as that user. The wake timers run
# as root and read it all the same.
{ ... }:
{
  age.secrets.ntfy-ups = {
    file = ../secrets/ntfy-ups.age;
    owner = "nutmon";
  };
}

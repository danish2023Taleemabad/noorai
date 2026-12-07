#!/usr/bin/env bash
#=====================================================================
# Network setup for the AI calling agent VM (run once, as root).
#
# The VM is dual-homed:
#   private  172.16.162.151/24 -> Nayatel voice only
#   public   115.x.x.x        -> default route, reaches OpenAI
#
# The critical detail: Nayatel's SBC at 10.50.161.40 is NOT on our /30,
# so without an explicit route it is simply unreachable and the trunk
# appears dead despite the link being up. Equally, the default route
# must NOT be sent down the private link -- that path carries voice only
# and Nayatel filter it, so the agent would lose access to OpenAI and
# every call would answer to silence.
#
# BEFORE USE, replace:
#   <<<PRIV_IF>>>   private interface name (e.g. eth1, ens4)
#=====================================================================
set -euo pipefail

PRIV_IF="<<<PRIV_IF>>>"
OUR_IP="172.16.162.151/24"
GATEWAY="172.16.162.1"
NAYATEL_SBC="10.50.161.40/32"

echo "==> Configuring ${PRIV_IF} (no VLAN tag -- Nayatel confirmed access port)"
ip addr replace "${OUR_IP}" dev "${PRIV_IF}"
ip link set "${PRIV_IF}" up

echo "==> Route to Nayatel's SBC via the private link"
ip route replace "${NAYATEL_SBC}" via "${GATEWAY}" dev "${PRIV_IF}"

echo "==> Verifying the default route does NOT point at the voice link"
if ip route show default | grep -q "${GATEWAY}"; then
  echo "!! ERROR: default route points at the Nayatel gateway." >&2
  echo "!! The agent will not be able to reach OpenAI. Fix before testing." >&2
  exit 1
fi
echo "    ok: default route leaves via the public interface"

echo "==> Reachability check"
ping -c2 -W2 "${GATEWAY}"   || echo "   (gateway did not answer ICMP -- may be filtered, not fatal)"
ping -c2 -W2 10.50.161.40   || echo "   (SBC did not answer ICMP -- may be filtered, not fatal)"

cat <<'NOTE'

Make this persistent for reboots. On Ubuntu with netplan, add to
/etc/netplan/60-nayatel.yaml (adjust the interface name):

network:
  version: 2
  ethernets:
    <<<PRIV_IF>>>:
      addresses: [172.16.162.151/24]
      routes:
        - to: 10.50.161.40/32
          via: 172.16.162.1
      # No gateway4 here on purpose: the default route stays on the
      # public interface.

Then: netplan apply
NOTE

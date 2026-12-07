# Phone calls via Nayatel SIP trunk

Runbook for putting the AI calling agent on a Pakistani phone number.

**This does not touch the WhatsApp path.** WhatsApp calls arrive at
`POST /webhook` and are bridged with WebRTC inside the app. Phone calls
take a completely separate route and need no application changes — the
`/openai/call` handler they use has been in production since September.
Nothing in this directory modifies application code.

## How a call flows

```
 caller dials 051 884 4020
        │
        ▼
 Nayatel SBC  10.50.161.40
        │   private /30, untagged
        ▼
 THIS VM  172.16.162.151        ← Asterisk relays, never answers
        │   public interface, TLS
        ▼
 sip:<PROJECT_ID>@sip.api.openai.com:5061
        │
        ▼   OpenAI posts realtime.call.incoming
 https://noorai-production.up.railway.app/openai/call
        │
        ▼   app accepts the call, attaches the prompt + tools,
            opens a WebSocket for tool calls and the transcript
```

OpenAI owns the audio. Asterisk only bridges the leg; the app only
handles signalling and context.

## Trunk parameters (confirmed by Nayatel, 2026-11-02)

| | |
|---|---|
| SIP peer (signalling + media) | `10.50.161.40` |
| Signalling | UDP, source port 5060 (confirmed) |
| Media | UDP 1024–65535 from their side |
| Authentication | Source IP only, no registration |
| Our address | `172.16.162.151/24`, gateway `172.16.162.1` |
| VLAN | None — access port |
| DIDs | `0518844020` – `0518844029` |
| Channels | 30 |
| DTMF | Inband |
| Codec | G.711 A-law (confirmed) |
| Activated | 30 Oct 2026 |
| Daily spend cap | PKR 1000 default |

## Before you start

Fill in five placeholders. Grep for them: `grep -rn '<<<' deploy/`

| Placeholder | Where to get it |
|---|---|
| `<<<OPENAI_PROJECT_ID>>>` | platform.openai.com -> Settings -> Project (`proj_...`), or the destination already configured in FlyNumber |
| `<<<PRIV_IF>>>` | the trunk-facing interface name on the VM -- `ip -br addr` |

Already filled in: the public address (`101.50.83.175`) is set in
`pjsip.conf`. SSH is deliberately not pinned to one source address in
`nftables.conf` -- this VPS has no guaranteed out-of-band console, so a
dynamic admin IP could lock us out. Narrow it once a static one exists.

## Steps

### 1. Network

```bash
sudo ./deploy/network/setup-network.sh
```

Refuses to continue if the default route points at the voice link,
because that failure mode is silent and confusing: the trunk works, the
call connects, and the caller hears nothing because the box can't reach
OpenAI.

### 2. Firewall

```bash
sudo cp deploy/network/nftables.conf /etc/nftables.conf
sudo nft -f /etc/nftables.conf
sudo systemctl enable --now nftables
```

Verify SIP is **not** exposed publicly — from anywhere off this box:

```bash
nmap -sU -p5060 <PUBLIC_IP>     # expect: filtered/closed
```

If that shows open, stop and fix it before going further.

### 3. Asterisk

```bash
sudo apt-get install -y asterisk
sudo cp deploy/asterisk/{pjsip,extensions,rtp}.conf /etc/asterisk/
sudo systemctl restart asterisk
```

### 4. OpenAI project webhook

platform.openai.com → Settings → Project → Webhooks:

* URL: `https://noorai-production.up.railway.app/openai/call`
* Copy the signing secret (`whsec_...`)

Then set it on Railway (project → Variables) and redeploy:

```
OPENAI_WEBHOOK_SECRET=whsec_...
```

Confirm it took effect in the Railway deploy logs:

```
SIP call webhook: https://noorai-production.up.railway.app/openai/call (signature verified)
```

If that line reads `DISABLED — set OPENAI_WEBHOOK_SECRET`, the endpoint
accepts unsigned POSTs from anyone — do not leave it in that state.

> The project webhook is a single URL. Repointing it moves **all** SIP
> calls to this host. It has no effect on WhatsApp, which arrives via
> the Meta webhook, not OpenAI's.

## Verify

```bash
sudo asterisk -rx "pjsip show endpoints"     # nayatel + openai, Avail
sudo asterisk -rx "pjsip show aors"
```

Then call `0518844020` from a mobile and watch:

```bash
sudo asterisk -rvvv          # live SIP + dialplan
```

Expected sequence: `Inbound DID=... raw CLI=03...` →
`Normalised CLI -> 923...` → `Dial(PJSIP/proj_...@openai)` → the agent
greets the caller.

In the Railway logs at the same time:

```bash
railway logs | grep sip
```

Expect `[sip xxxxxxxx] ▶ incoming from 923...`.

## Troubleshooting

| Symptom | Cause |
|---|---|
| No INVITE reaches Asterisk | Missing route to `10.50.161.40`, or firewall interface name wrong |
| INVITE arrives, call fails instantly | `type=identify` not matching — confirm their source IP really is `10.50.161.40` |
| Call connects, caller hears silence | Either the default route is on the voice link (check `curl -sI https://api.openai.com/v1`), or cloud NAT — see the CLOUD NAT block in `pjsip.conf` |
| OpenAI rejects with `488` | They want encrypted media — uncomment `media_encryption = sdes` in `pjsip.conf` |
| Agent treats every caller as new | CLI normalisation. Compare the `Normalised CLI ->` log line against an actual stored number; they must be the same format |
| `UNEXPECTED DID FORMAT` in logs | Nayatel present DIDs differently than assumed — read the logged value and fix the pattern in `extensions.conf` |

## Still open

**VM access.** This runs on a VM in Nayatel's cloud (confirmed -- the
"ONT Port: 3" line in their activation note is boilerplate and does not
apply). Still needed from them: credentials, the public IP, the OS, and
the interface names.

**UAN.** Unanswered across two emails. `051` is an Islamabad landline and
the helpline serves teachers nationwide, so callers elsewhere pay
national rates. Not technical; chase on commercial grounds before the
number is printed anywhere.

**Daily spend cap.** Nayatel ask you to confirm a PKR figure (default
1000/day). Inbound calls do not draw on it -- the caller pays -- so for
an inbound-only service the cap only ever limits outbound, which this
dialplan cannot generate. Confirming the default, or lower, costs
nothing operationally.

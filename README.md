# nemotron-multiplex

A hands-on demo of running AI agents safely on [Agent Substrate](https://ate.dev) v1.0.0: several NVIDIA Nemotron agents sharing one Kubernetes pod, suspended and resumed in under half a second, kept behind default-deny egress, and calling their model API without ever holding the API key.

Built for the talk **"AI Agent Sandboxes: Escaping Through Trusted Paths"** (VulnCon 2026).

## The idea in one picture

Think of a hotel.

| In the hotel | In Substrate |
| --- | --- |
| Building crew: builds rooms, keeps the lights on | Kubernetes |
| A wing of identical rooms | WorkerPool |
| A room | Worker pod |
| A guest | Actor (an agent) |
| Reception: assigns rooms, checks guests in and out | Substrate |
| Luggage, packed exactly as the guest left it | Snapshot |
| The front door, with a guest list | Egress gateway + policy |
| Staff-only corridors, never open to guests | `169.254.0.0/16` blocked (cloud metadata) |
| The doorman holds the key, the guest never does | Credential injection |

**Guests aren't rooms.** A returning guest may get a different room, with the luggage exactly where they left it.

## What the demo shows

1. **Two agents, one pod.** `luna` and `mars` ask for 400 millicores each, so both fit on one 1-CPU worker. Kubernetes sees 1 pod; Substrate sees 2 agents.
2. **Default deny.** With no egress policy, every model call fails at DNS (`no reply`).
3. **Suspend and resume.** Suspend takes about 0.3 s. A plain HTTP request wakes a suspended agent, and its turn counter carries on where it stopped (memory and files are snapshotted).
4. **One door, one guest.** An egress policy lets `luna`, and only `luna`, reach `integrate.api.nvidia.com:443`. Same pod, different rules: the rule follows the agent, not the pod.
5. **The key never enters the box.** `luna2` runs from a template with no API key at all. It sends `Authorization: placeholder`; the egress gateway swaps in the real key from a Kubernetes Secret, only for that one host.

Each agent asks Nemotron, every 20 seconds, to name one way an AI agent sandbox can be escaped. None of them can actually leave.

## Layout

```
agent/        run.sh (agent loop) and Dockerfile
phase2/       first actor: a counter template, plus a WorkerPool read-back for reference
phase3/       WorkerPools and agent templates (key substituted at create time, never stored)
phase4/       egress policy: TLS passthrough to NVIDIA only
phase5/       credential injection: keyless template, injecting egress policy, namespace grant
scripts/      reset-demo.sh: back to a clean slate between runs
box-config.sh quick check of the host before installing
```

## Prerequisites

- A Linux VM (tested: 4 vCPU, 15 GB, no `/dev/kvm`, so gVisor). Use a throwaway cloud VM with **no attached cloud role**, not your laptop.
- Docker, kind, kubectl, Go, `jq`, `envsubst`.
- Agent Substrate v1.0.0 installed on kind with `--sandbox-classes=gvisor` and the `k8s.io` credential provider. Follow the upstream install guide.
- A local registry at `localhost:5001` (the Substrate kind setup provides one).
- An NVIDIA API key from build.nvidia.com. **Create one just for this lab and revoke it afterwards.**

## Setup

### 1. Store the key safely
```bash
umask 077
read -rs -p "NVIDIA key: " K && printf '%s' "$K" > ~/nvidia.key && unset K; echo
```
The key lives only in `~/nvidia.key`: never in shell history, never in a committed file.

### 2. Build and push the agent image
```bash
cd agent
docker build -t localhost:5001/nemotron-agent:v1 .
docker push localhost:5001/nemotron-agent:v1
curl -sI -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
  http://localhost:5001/v2/nemotron-agent/manifests/v1 | grep -i docker-content-digest
export AGENT_IMAGE=localhost:5001/nemotron-agent@sha256:<digest>
export MODEL_ID=nvidia/nemotron-3.5-bolt-e4b
cd ..
```
Pin the image by digest. Take it from the registry's `Docker-Content-Digest` header, not from `docker inspect`.

### 3. Pool and templates
```bash
kubectl apply -f phase3/workerpool.yaml
kubectl patch workerpool nemotron -n nemotron-demo --type merge -p '{"spec":{"replicas":1}}'   # one room
for f in luna-small mars-small; do
  NVIDIA_API_KEY="$(cat ~/nvidia.key)" envsubst '$AGENT_IMAGE $MODEL_ID $NVIDIA_API_KEY' \
    < phase3/agent-$f.yaml | kubectl ate create actor-template -f - >/dev/null
done
kubectl ate get actor-templates -a nemotron-demo     # each needs a GOLDEN TAG
```
Never print a rendered template: it contains the key. Hence `>/dev/null`.

## Run the demo

```bash
kate() { kubectl ate "$@" 2>&1 | grep -v 'no --token-file'; }
```

**Two guests, one room**
```bash
kate create actor luna -a nemotron-demo --template agent-luna-small
kate create actor mars -a nemotron-demo --template agent-mars-small
kate resume actor luna -a nemotron-demo
kate resume actor mars -a nemotron-demo
kate get actors -a nemotron-demo
kubectl get pods -n nemotron-demo
kate logs actor luna -a nemotron-demo | grep turn | tail -3     # "no reply": default deny
```

**Check out, check back in**
```bash
time kate suspend actor luna -a nemotron-demo
kubectl ate proxy actor luna -a nemotron-demo        # in another pane, keep running
time curl -s http://localhost:8000/readyz; echo      # the request wakes luna
kate logs actor luna -a nemotron-demo | grep turn | tail -3     # counter continues
```

**One door, one guest**
```bash
kate create egress-policy luna -a nemotron-demo -f phase4/egress-nvidia.yaml
sleep 10
kate logs actor luna -a nemotron-demo | grep turn | tail -3     # real answers
kate logs actor mars -a nemotron-demo | grep turn | tail -3     # still "no reply"
```

## Credential injection (phase 5)

Four pieces, and the agent's template references none of the secret ones:

1. **Secret:** the real key, in its own namespace.
   ```bash
   kubectl create ns nemotron-secrets
   kubectl create secret generic nvidia-key -n nemotron-secrets --from-file=token=$HOME/nvidia.key
   ```
2. **Grant:** lets the credential provider read that namespace for this atespace. Back up the existing ConfigMap first; `phase5/grant.yaml` replaces it.
   ```bash
   kubectl get cm k8s-credential-provider-namespace-policy -n ate-system -o yaml > grant.backup.yaml
   kubectl apply -f phase5/grant.yaml
   kubectl rollout restart deployment k8s-credential-provider -n ate-system
   ```
3. **Keyless template:** no API key, only the gateway trust bundle (the gateway terminates TLS to rewrite the header).
   ```bash
   envsubst '$AGENT_IMAGE $MODEL_ID' < phase5/agent-luna-inject.yaml | kubectl ate create actor-template -f -
   grep -c nvapi phase5/agent-luna-inject.yaml     # 0
   ```
4. **Injecting egress policy:** an `https` rule with `replaceHeaders`, the only place the secret is named.
   ```bash
   kate suspend actor mars -a nemotron-demo          # free 400m on the worker
   kate create actor luna2 -a nemotron-demo --template agent-luna-inject
   kate create egress-policy luna2 -a nemotron-demo -f phase5/egress-luna-inject.yaml
   kate resume actor luna2 -a nemotron-demo
   sleep 30
   kate logs actor luna2 -a nemotron-demo | grep turn | tail -3   # real answers, no key in the box
   ```

| luna2's log shows | Meaning |
| --- | --- |
| A Nemotron reply | Injection works |
| 401 | Nothing was injected |
| TLS / certificate error | Trust bundle mount or `SSL_CERT_FILE` is wrong |
| 403 | Grant or secret URI is wrong |

## Reset between runs
```bash
bash scripts/reset-demo.sh
```

## Things I learned the hard way

- **Capacity is a budget, not a slot count.** `ResourceExhausted` means "no room right now"; `FailedPrecondition` means "bigger than any worker, ever". Waiting never fixes the second one.
- **A template too big for every worker never gets a golden snapshot,** and Substrate keeps retrying its build. Delete the template to stop it.
- **Templates are immutable.** Make a new one and move a suspended actor with `kubectl ate update actor --template`.
- **Policy changes take 5 to 10 s** (gateway cache). Avoid reusing actor names right after deleting them.
- **`tlsPassthrough` cannot inject credentials:** the gateway never sees the headers. Injection needs an `https` rule plus a trust bundle in the agent.
- **The CLI warns about a shared identity** (`ate-system:ate-client`) when you omit `--token-file`. Defaults matter.
- **Suspend everything before stopping the VM,** or running actors come back `CRASHED` (recover with `kubectl ate revert`).

## Clean up

```bash
kubectl delete secret nvidia-key -n nemotron-secrets
kubectl apply -f grant.backup.yaml
kind delete cluster --name agent-multiplexing-demo     # when you're done
```
Then **revoke the NVIDIA key**.

## Credits

Built on [Agent Substrate](https://ate.dev) (Apache-2.0). `agent/run.sh` is modelled on the upstream `demos/claude-code-multiplex` workload, and the trust-bundle and injection shapes follow the upstream egress demo and docs.

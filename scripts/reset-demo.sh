#!/usr/bin/env bash
# Reset the Nemotron demo: no actors, no policies, no large pool. Templates and the main pool stay.
set -u
NS=nemotron-demo
D=~/substrate/demos/nemotron-multiplex/phase3
q() { kubectl ate "$@" 2>&1 | grep -v 'no --token-file'; }

echo "== removing actors and egress policies"
for a in luna mars; do
  q delete egress-policy $a -a $NS >/dev/null
  q delete actor $a -a $NS >/dev/null
done

echo "== removing the large pool and nova-xl template (the demo re-adds them)"
kubectl delete workerpool nemotron-large -n $NS --ignore-not-found
q delete actor-template agent-nova-xl -a $NS >/dev/null

echo "== making sure the base templates exist"
for f in luna-small mars-small; do
  if ! q get actor-template agent-$f -a $NS >/dev/null 2>&1 | grep -q .; then :; fi
  NVIDIA_API_KEY="$(cat ~/nvidia.key)" envsubst '$AGENT_IMAGE $MODEL_ID $NVIDIA_API_KEY' \
    < $D/agent-$f.yaml | kubectl ate create actor-template -f - >/dev/null 2>&1 && echo "created template agent-$f"
done

echo "== waiting 15s so the gateway's policy cache (10s) forgets deleted actors"
sleep 15
q get actors -a $NS
q get actor-templates -a $NS
kubectl get pods -n $NS

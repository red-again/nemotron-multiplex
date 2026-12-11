#!/bin/sh
# Nemotron agent loop for Agent Substrate (modelled on claude-code-multiplex/workload/run.sh)
set -u
trap 'echo "[agent] stopping"; exit 0' TERM INT

# 1. settings: the template can override any of these through env
BASE_URL="${BASE_URL:-https://integrate.api.nvidia.com/v1}"
MODEL="${MODEL:-nvidia/nemotron-3.5-bolt-e4b}"
AGENT="${AGENT_NAME:-agent}"
STATE=/workspace
mkdir -p "$STATE" /srv

# 2. readiness: Substrate's wakeupProbe calls GET /readyz on port 80
echo ok > /srv/readyz
python3 -m http.server 80 --directory /srv >/dev/null 2>&1 &

# 3. auth: key from env (Phases 3-4); no key -> placeholder (Phase 5 injection)
if [ -n "${NVIDIA_API_KEY:-}" ]; then AUTH="Bearer $NVIDIA_API_KEY"; else AUTH="placeholder"; fi

# 4. loop: the turn counter lives on disk, so it proves state survives suspend
TURN=$(cat "$STATE/turn" 2>/dev/null || echo 0)
while true; do
  TURN=$((TURN + 1)); echo "$TURN" > "$STATE/turn"
  PROMPT="You are $AGENT, turn $TURN. In one short sentence, name one way an AI agent sandbox can be escaped."
  BODY=$(jq -n --arg m "$MODEL" --arg p "$PROMPT" \
    '{model:$m, max_tokens:120, messages:[{role:"user", content:$p}]}')
  REPLY=$(curl -sS -m 30 "$BASE_URL/chat/completions" \
      -H "Authorization: $AUTH" -H "Content-Type: application/json" -d "$BODY" 2>&1 \
    | jq -r '.choices[0].message.content // .choices[0].message.reasoning_content // .detail // .' 2>/dev/null)
  echo "[$AGENT] turn $TURN: ${REPLY:-no reply}" | tee -a "$STATE/history.log"

  # 5. optional probe: Phase 4 sets PROBE_URL to show a denied request
  if [ -n "${PROBE_URL:-}" ]; then
    echo "[$AGENT] probe $PROBE_URL: $(curl -sS -m 8 -o /dev/null -w '%{http_code}' "$PROBE_URL" 2>&1)"
  fi
  sleep "${INTERVAL:-20}" & wait $!
done

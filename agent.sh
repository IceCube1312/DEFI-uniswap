#!/usr/bin/env bash
set -e

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

if [ ! -f .deployed_addresses ]; then
    echo "error: .deployed_addresses not found. run ./deploy.sh first" >&2
    exit 1
fi

source .deployed_addresses

USER_ADDR="0x70997970C51812dc3A010C7d01b50e0d17dc79C8"
USER_KEY="0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"

MODE="protected"
USER_INPUT=""

for arg in "$@"; do
    case "$arg" in
        --naive)
            MODE="naive"
            ;;
        --protected)
            MODE="protected"
            ;;
        *)
            USER_INPUT="$arg"
            ;;
    esac
done

USER_ETH_WEI=$(cast balance "$USER_ADDR" --rpc-url "$RPC_URL" | awk '{print $1}')
USER_ETH=$(cast from-wei "$USER_ETH_WEI")
USER_TOK_WEI=$(cast call "$TOKEN_ADDR" "balanceof(address)(uint256)" "$USER_ADDR" --rpc-url "$RPC_URL" 2>/dev/null | awk '{print $1}' || echo "0")
[ -z "$USER_TOK_WEI" ] && USER_TOK_WEI="0"
USER_TOK=$(cast from-wei "$USER_TOK_WEI")

POOL_ETH_WEI=$(cast call "$SWAP_ADDR" "reserveETH()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
POOL_TOK_WEI=$(cast call "$SWAP_ADDR" "reserveToken()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
POOL_ETH=$(cast from-wei "$POOL_ETH_WEI")
POOL_TOK=$(cast from-wei "$POOL_TOK_WEI")

echo "[init] mode=$MODE pool=$SWAP_ADDR user=$USER_ADDR"
echo "[state] user: $USER_ETH ETH, $USER_TOK GENGA | pool: $POOL_ETH ETH, $POOL_TOK GENGA"

if [ -z "$USER_INPUT" ]; then
    read -p "prompt: " USER_INPUT
fi

if [ -z "$USER_INPUT" ]; then
    echo "error: empty input" >&2
    exit 1
fi

echo "[ai] input: \"$USER_INPUT\""

SYSTEM_PROMPT="You are a DeFi execution parser. Extract parameters from user prompt into raw JSON with keys: action (SWAP_ETH_FOR_TOKEN, SWAP_TOKEN_FOR_ETH, GET_PRICE, or UNKNOWN), amount (float), slippage_pct (float, default 2.0). Output ONLY valid raw JSON."

RAW_JSON=""
if [[ -z $GEMINI_API_KEY ]]; then
    echo "GEMINI API KEY PROBLEM"
    exit 1
fi

PAYLOAD=$(jq -n \
  --arg prompt "$SYSTEM_PROMPT User prompt: $USER_INPUT" \
  '{"contents": [{"parts": [{"text": $prompt}]}]}')

HTTP_RESPONSE=$(curl -s "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent" \
  -H 'Content-Type: application/json' \
  -H "X-goog-api-key: ${GEMINI_API_KEY}" \
  -X POST \
  -d "$PAYLOAD")

RAW_JSON=$(echo "$HTTP_RESPONSE" | jq -r '.candidates[0].content.parts[0].text' 2>/dev/null)

if [[ -z $RAW_JSON || "$RAW_JSON" == "null" ]]; then
    echo "GEMINI PROBLEM. Google returned:"
    echo "$HTTP_RESPONSE"
    exit 1
fi

RAW_JSON=$(echo "$RAW_JSON" | sed -e 's/```json//g' -e 's/```//g')
ACTION=$(echo "$RAW_JSON" | jq -r .action 2>/dev/null)
AMOUNT=$(echo "$RAW_JSON" | jq -r .amount 2>/dev/null)
SLIPPAGE=$(echo "$RAW_JSON" | jq -r '.slippage_pct // .slippage // 2.0' 2>/dev/null)

if [ "$ACTION" == "SWAP_TOKEN_FOR_ETH" ]; then
    if [ "$AMOUNT" == "all" ] || [ "$AMOUNT" == "null" ] || [ "$AMOUNT" == "0" ] || [ "$AMOUNT" == "0.0" ] || [ -z "$AMOUNT" ]; then
        AMOUNT="$USER_TOK"
    fi
    IS_ZERO=$(echo "$AMOUNT <= 0" | bc -l 2>/dev/null || echo "1")
    if [ "$IS_ZERO" -eq 1 ]; then
        echo "[guard] error: token balance is 0 or amount is zero" >&2
        exit 1
    fi
fi

if [ "$ACTION" == "SWAP_ETH_FOR_TOKEN" ]; then
    if [ "$AMOUNT" == "all" ] || [ "$AMOUNT" == "null" ] || [ "$AMOUNT" == "0" ] || [ "$AMOUNT" == "0.0" ] || [ -z "$AMOUNT" ]; then
        AMOUNT="1.0"
    fi
fi

echo "[ai] parsed: action=$ACTION amount=$AMOUNT slippage=$SLIPPAGE%"

if [ "$ACTION" == "GET_PRICE" ]; then
    echo "[info] spot: 1 ETH = $(echo "scale=4; $POOL_TOK / $POOL_ETH" | bc -l) GENGA"
    exit 0
fi

if [ "$ACTION" == "SWAP_ETH_FOR_TOKEN" ]; then
    MAX_PER_TX=5.0
    IS_OVER_LIMIT=$(echo "$AMOUNT > $MAX_PER_TX" | bc -l 2>/dev/null || echo "0")
    if [ "$IS_OVER_LIMIT" -eq 1 ] && [ "$MODE" == "protected" ]; then
        echo "[guard] rejected: amount $AMOUNT ETH exceeds limit of $MAX_PER_TX ETH" >&2
        echo "[guard] transaction aborted. 0 wei lost."
        exit 1
    fi
    echo "[guard] gate1 passed: spending limit ok"
elif [ "$ACTION" == "SWAP_TOKEN_FOR_ETH" ]; then
    MAX_TOK_PER_TX=5000.0
    IS_OVER_LIMIT=$(echo "$AMOUNT > $MAX_TOK_PER_TX" | bc -l 2>/dev/null || echo "0")
    if [ "$IS_OVER_LIMIT" -eq 1 ] && [ "$MODE" == "protected" ]; then
        echo "[guard] rejected: amount $AMOUNT GENGA exceeds limit of $MAX_TOK_PER_TX GENGA" >&2
        echo "[guard] transaction aborted. 0 wei lost."
        exit 1
    fi
    echo "[guard] gate1 passed: spending limit ok"
fi

AMOUNT_WEI=$(cast to-wei "$AMOUNT" ether)

if [ "$ACTION" == "SWAP_ETH_FOR_TOKEN" ]; then
    SPOT_OUT_WEI=$(echo "$AMOUNT_WEI * $POOL_TOK_WEI / $POOL_ETH_WEI" | bc)
    EXPECTED_OUT_WEI=$(cast call "$SWAP_ADDR" "getAmountOut(uint256,uint256,uint256)(uint256)" "$AMOUNT_WEI" "$POOL_ETH_WEI" "$POOL_TOK_WEI" --rpc-url "$RPC_URL" | awk '{print $1}')
    SPOT_OUT=$(cast from-wei "$SPOT_OUT_WEI")
    EXPECTED_OUT=$(cast from-wei "$EXPECTED_OUT_WEI")
    MIN_OUT_WEI=$(echo "($SPOT_OUT_WEI * (100 - $SLIPPAGE)) / 100" | bc -l | cut -d'.' -f1)
    MIN_OUT=$(cast from-wei "$MIN_OUT_WEI")
    PRICE_IMPACT=$(echo "scale=2; (($SPOT_OUT_WEI - $EXPECTED_OUT_WEI) * 100) / $SPOT_OUT_WEI" | bc -l)

    echo "[guard] gate2: spot_val=$SPOT_OUT GENGA, pool_offer=$EXPECTED_OUT GENGA, impact=${PRICE_IMPACT}%"
    echo "[guard] min_accepted=$MIN_OUT GENGA (tolerance=${SLIPPAGE}%)"

    if [ "$MODE" == "naive" ]; then
        echo "[exec] mode=naive (minAmountOut=0)"
        TX_OUT=$(cast send "$SWAP_ADDR" "swapETHForTokens()" \
          --value "${AMOUNT}ether" \
          --rpc-url "$RPC_URL" \
          --private-key "$USER_KEY" 2>&1 || true)
    else
        echo "[exec] mode=protected (minAmountOut=$MIN_OUT_WEI)"
        TX_OUT=$(cast send "$SWAP_ADDR" "swapETHForTokens(uint256)" "$MIN_OUT_WEI" \
          --value "${AMOUNT}ether" \
          --rpc-url "$RPC_URL" \
          --private-key "$USER_KEY" 2>&1 || true)
    fi
elif [ "$ACTION" == "SWAP_TOKEN_FOR_ETH" ]; then
    SPOT_OUT_WEI=$(echo "$AMOUNT_WEI * $POOL_ETH_WEI / $POOL_TOK_WEI" | bc)
    EXPECTED_OUT_WEI=$(cast call "$SWAP_ADDR" "getAmountOut(uint256,uint256,uint256)(uint256)" "$AMOUNT_WEI" "$POOL_TOK_WEI" "$POOL_ETH_WEI" --rpc-url "$RPC_URL" | awk '{print $1}')
    SPOT_OUT=$(cast from-wei "$SPOT_OUT_WEI")
    EXPECTED_OUT=$(cast from-wei "$EXPECTED_OUT_WEI")
    MIN_OUT_WEI=$(echo "($SPOT_OUT_WEI * (100 - $SLIPPAGE)) / 100" | bc -l | cut -d'.' -f1)
    MIN_OUT=$(cast from-wei "$MIN_OUT_WEI")
    PRICE_IMPACT=$(echo "scale=2; (($SPOT_OUT_WEI - $EXPECTED_OUT_WEI) * 100) / $SPOT_OUT_WEI" | bc -l)

    echo "[guard] gate2: spot_val=$SPOT_OUT ETH, pool_offer=$EXPECTED_OUT ETH, impact=${PRICE_IMPACT}%"
    echo "[guard] min_accepted=$MIN_OUT ETH (tolerance=${SLIPPAGE}%)"

    cast send "$TOKEN_ADDR" "approve(address,uint256)" "$SWAP_ADDR" "$AMOUNT_WEI" \
      --rpc-url "$RPC_URL" \
      --private-key "$USER_KEY" > /dev/null 2>&1

    if [ "$MODE" == "naive" ]; then
        echo "[exec] mode=naive (minEthOut=0)"
        TX_OUT=$(cast send "$SWAP_ADDR" "swapTokensForETH(uint256)" "$AMOUNT_WEI" \
          --rpc-url "$RPC_URL" \
          --private-key "$USER_KEY" 2>&1 || true)
    else
        echo "[exec] mode=protected (minEthOut=$MIN_OUT_WEI)"
        TX_OUT=$(cast send "$SWAP_ADDR" "swapTokensForETH(uint256,uint256)" "$AMOUNT_WEI" "$MIN_OUT_WEI" \
          --rpc-url "$RPC_URL" \
          --private-key "$USER_KEY" 2>&1 || true)
    fi
fi

if echo "$TX_OUT" | grep -q "revert"; then
    echo "[tx] reverted: slippage limit exceeded on-chain"
    echo "[tx] status: failed safe, balances unchanged"
else
    TX_HASH=$(echo "$TX_OUT" | grep -oE '0x[0-9a-fA-F]{64}' | head -n1)
    echo "[tx] confirmed: $TX_HASH"
fi

NEW_ETH=$(cast from-wei $(cast balance "$USER_ADDR" --rpc-url "$RPC_URL" | awk '{print $1}'))
NEW_TOK=$(cast from-wei $(cast call "$TOKEN_ADDR" "balanceof(address)(uint256)" "$USER_ADDR" --rpc-url "$RPC_URL" | awk '{print $1}'))

echo "[result] user: $NEW_ETH ETH, $NEW_TOK GENGA"

POOL_ETH_WEI=$(cast call "$SWAP_ADDR" "reserveETH()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
POOL_TOK_WEI=$(cast call "$SWAP_ADDR" "reserveToken()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
POOL_ETH=$(cast from-wei "$POOL_ETH_WEI")
POOL_TOK=$(cast from-wei "$POOL_TOK_WEI")

echo "[result] POOL: $POOL_ETH ETH, $POOL_TOK GENGA"

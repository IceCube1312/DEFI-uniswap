#!/usr/bin/env bash
set -e 
#returning if any commands returns non zero

RPC_URL="http://127.0.0.1:8545" 

#private key of node 0 from anvil which we use as the deployer
DEPLOYER_KEY="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"

if ! cast block-number --rpc-url "$RPC_URL" > /dev/null 2>&1; then
    echo "error: anvil node not reachable at $RPC_URL" >&2
    exit 1
fi

TOKEN_OUTPUT=$(forge create src/mega.sol:GENGA_20 \
  --rpc-url "$RPC_URL" \
  --private-key "$DEPLOYER_KEY" \
  --broadcast)
TOKEN_ADDR=$(echo "$TOKEN_OUTPUT" | grep "Deployed to:" | awk '{print $3}')
echo "deployed: genga_20 at $TOKEN_ADDR"

SWAP_OUTPUT=$(forge create src/SimpleSwap.sol:SimpleSwap \
  --rpc-url "$RPC_URL" \
  --private-key "$DEPLOYER_KEY" \
  --broadcast \
  --constructor-args "$TOKEN_ADDR")
SWAP_ADDR=$(echo "$SWAP_OUTPUT" | grep "Deployed to:" | awk '{print $3}')
echo "deployed: simpleswap at $SWAP_ADDR"

cast send "$TOKEN_ADDR" "approve(address,uint256)" "$SWAP_ADDR" 10000000000000000000000 \
  --rpc-url "$RPC_URL" \
  --private-key "$DEPLOYER_KEY" > /dev/null

cast send "$SWAP_ADDR" "addLiquidity(uint256)" 10000000000000000000000 \
  --value 10ether \
  --rpc-url "$RPC_URL" \
  --private-key "$DEPLOYER_KEY" > /dev/null

cat <<EOF > .deployed_addresses
TOKEN_ADDR=$TOKEN_ADDR
SWAP_ADDR=$SWAP_ADDR
RPC_URL=$RPC_URL
EOF

ETH_RES=$(cast call "$SWAP_ADDR" "reserveETH()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
TOK_RES=$(cast call "$SWAP_ADDR" "reserveToken()(uint256)" --rpc-url "$RPC_URL" | awk '{print $1}')
echo "liquidity: $(cast from-wei "$ETH_RES") ETH / $(cast from-wei "$TOK_RES") GENGA"
echo "config written: .deployed_addresses"

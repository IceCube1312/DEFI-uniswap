pragma solidity ^0.8.13;

import "./mega.sol";

contract SimpleSwap {
	GENGA_20 public token;

	uint256 public reserveETH;
	uint256 public reserveToken;

	event LiquidityAdded(uint256 ethAmount, uint256 tokenAmount);
	event Swapped(address indexed user, string direction, uint256 amountIn, uint256 amountOut);

	constructor(address _tokenAddress) {
		token = GENGA_20(_tokenAddress);
	}

	// adding initial ETH and token balance
	// eth via the call and tokens via token.transfer_from
	function addLiquidity(uint256 _tokenAmount) public payable {
		require(msg.value > 0, "Must provide ETH");
		require(_tokenAmount > 0, "Must provide Tokens");

		reserveETH += msg.value;
		reserveToken += _tokenAmount;
		emit LiquidityAdded(msg.value, _tokenAmount);

		bool success = token.transfer_from(msg.sender, address(this), _tokenAmount);
		require(success, "Token transfer failed");
	}

	// constant Product formula (x + dx)(y - dy) = xy with 0.3% fee
	// dy = (ydx)/(x + dx)
	function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
		require(amountIn > 0, "[INSUFFICIENT AMOUNT IN]");
		require(reserveIn > 0 && reserveOut > 0, "[INSUFFICIENT LIQUIDITY]");
		uint256 amountInWithFee = amountIn * 997;
		uint256 numerator = reserveOut * amountInWithFee;
		uint256 denominator = (reserveIn * 1000) + amountInWithFee;
		return numerator / denominator;
	}

	// unconstrained (vulnerable naive AI execution with 0 slippage guard)
	// calls the function below with zero min_value
	function swapETHForTokens() external payable returns (uint256) {
		return swapETHForTokens(0);
	}

	// protected swap with explicit slippage threshold (minAmountOut)
	function swapETHForTokens(uint256 minAmountOut) public payable returns (uint256 tokenOut) {
		require(msg.value > 0, "[NO ETH SENT]");
		require(reserveETH > 0 && reserveToken > 0, "[NO LIQUIDITY]");

		tokenOut = getAmountOut(msg.value, reserveETH, reserveToken);

		require(tokenOut > 0, "[TOKEN AMOUNT 0 OR LESS]");
		require(tokenOut >= minAmountOut, "[AMOUNT OUT LESS THAN LIMIT]");
		require(reserveToken >= tokenOut, "[NOT ENOUGH TOKENS]");

		reserveETH += msg.value;
		reserveToken -= tokenOut;
		emit Swapped(msg.sender, "ETH_TO_TOKEN", msg.value, tokenOut);

		token.transfer_to(tokenOut, msg.sender);
	}

	// unconstrained (naive AI execution)
	function swapTokensForETH(uint256 _tokenIn) external returns (uint256) {
		return swapTokensForETH(_tokenIn, 0);
	}

	//protected swap with explicit slippage threshold (minEthOut)
	function swapTokensForETH(uint256 _tokenIn, uint256 minEthOut) public returns (uint256 ethOut) {
		require(_tokenIn > 0, "[NO TOKENS SENT]");
		require(reserveETH > 0 && reserveToken > 0, "[NO LIQUIDITY]");

		ethOut = getAmountOut(_tokenIn, reserveToken, reserveETH);

		require(ethOut > 0, "[ETH OUT LESS THAN OR EQUAL TO ZERO]");
		require(ethOut >= minEthOut, "[ETHOUT LESS THAN MIN CONSTRAINT]");
		require(reserveETH >= ethOut, "[RAN OUT OF ETH IN RESERVES]");

		reserveToken += _tokenIn;
		reserveETH -= ethOut;
		emit Swapped(msg.sender, "TOKEN_TO_ETH", _tokenIn, ethOut);

		bool success = token.transfer_from(msg.sender, address(this), _tokenIn);
		require(success, "[TOKEN TRANSFER FAILED]");

		(bool ethSuccess, ) = msg.sender.call{value: ethOut}("");
		require(ethSuccess, "ETH TRANSFER FAILED");
	}
}

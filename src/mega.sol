pragma solidity ^0.8.13;

contract GENGA_20{
	mapping (address => uint256) mega_map;
	mapping (address => mapping(address=>uint256)) public allowance; //(from,to)
	string public constant name = "MEGA MEGA";
	string public constant symbol = "MEGA";
	uint8 public constant deciamls = 18;
	uint256 public in_market= 0;
	constructor() {
		mega_map[msg.sender] = 1_000_000 * 10 ** 18;
		in_market = mega_map[msg.sender];
	}
	event transfer_init(
		address indexed _from, address indexed _to, uint256 _value
	);
	event transfer_confirmed(
		address indexed _from, address indexed _to, uint256 _value
	);
	event approval_init(
		address indexed _from, address indexed _to, uint256 _value
	);
	event approval_confirmed(
		address indexed _from, address indexed _to, uint256 _value
	);
	function total_supply() public view returns(uint256){
		return in_market;
	}
	function balanceof(address _of) public view returns(uint256){
		return mega_map[_of];
	}
	function _transfer(address _to, uint256 _value,address _from) internal{
		emit transfer_init(_from,_to,_value);
		require(balanceof(_from) >= _value, "[INSUFFICIENT FUNDS]");
		mega_map[_to] += _value;
		mega_map[_from] -= _value;
		emit transfer_confirmed(_from,_to,_value);
	}
	function transfer_to(uint256 _value,address _to) public{ 
		_transfer(_to,_value,msg.sender);
	}
	function approve(address _to, uint256 _value) public returns(bool){
		emit approval_init(msg.sender,_to,_value);
		allowance[msg.sender][_to] = _value;
		emit approval_confirmed(msg.sender,_to,_value);
		return true;
	}
	function transfer_from(address _from,address _to,uint256 _value) public returns(bool){
		require(allowance[_from][_to] >= _value,"[TRANSACTION NOT APPROVED]");
		_transfer(_to,_value,_from);
		allowance[_from][_to] -= _value;
		return true;
	}
}

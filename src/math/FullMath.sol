// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @notice Full precision floor(x * y / denominator), with a non-reverting
///         failure result when the quotient cannot fit in uint256.
/// @dev Uses the 512-bit product and modular-inverse algorithm from Uniswap's
///      MIT-licensed FullMath. The caller decides how to report invalid trades.
library FullMath {
    function tryMulDiv(uint256 x, uint256 y, uint256 denominator)
        internal
        pure
        returns (uint256 result, bool ok)
    {
        if (denominator == 0) return (0, false);
        unchecked {
            uint256 low;
            uint256 high;
            assembly {
                let mm := mulmod(x, y, not(0))
                low := mul(x, y)
                high := sub(sub(mm, low), lt(mm, low))
            }
            if (high == 0) return (low / denominator, true);
            if (denominator <= high) return (0, false);

            uint256 remainder;
            assembly {
                remainder := mulmod(x, y, denominator)
                high := sub(high, gt(remainder, low))
                low := sub(low, remainder)
            }

            uint256 twos = denominator & (0 - denominator);
            assembly {
                denominator := div(denominator, twos)
                low := div(low, twos)
                twos := add(div(sub(0, twos), twos), 1)
            }
            low |= high * twos;

            uint256 inverse = (3 * denominator) ^ 2;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            inverse *= 2 - denominator * inverse;
            return (low * inverse, true);
        }
    }
}

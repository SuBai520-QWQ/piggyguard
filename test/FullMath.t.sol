// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { FullMath } from "../src/math/FullMath.sol";

contract FullMathTest is Test {
    function testFuzz_CancelledFactorPreservesEntireUint256Range(uint256 x, uint256 factor) public pure {
        if (factor == 0) factor = 1;
        (uint256 quotient, bool ok) = FullMath.tryMulDiv(x, factor, factor);
        assertTrue(ok);
        assertEq(quotient, x);
    }

    function testFuzz_FractionRoundsDownAcrossEntireUint256Range(uint256 x, uint256 denominator)
        public
        pure
    {
        if (denominator < 2) denominator = 2;
        // x * (d - 1) / d = x - ceil(x / d); no large multiplication
        // is needed in this independent oracle.
        uint256 ceiling = x / denominator + (x % denominator == 0 ? 0 : 1);
        (uint256 quotient, bool ok) = FullMath.tryMulDiv(x, denominator - 1, denominator);
        assertTrue(ok);
        assertEq(quotient, x - ceiling);
    }

    function testUnrepresentableQuotientAndZeroDenominatorReturnFailure() public pure {
        (uint256 quotient, bool ok) = FullMath.tryMulDiv(type(uint256).max, 2, 1);
        assertFalse(ok);
        assertEq(quotient, 0);
        (quotient, ok) = FullMath.tryMulDiv(1, 1, 0);
        assertFalse(ok);
        assertEq(quotient, 0);
    }
}

// SPDX-License-Identifier: MIT

pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {DeployDSC} from "../../script/DeployDSC.s.sol";
import {DecentralizedStableCoin} from "../../src/DecentralizedStableCoin.sol";
import {DSCEngine} from "../../src/DSCEngine.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

contract DSCEngineTest is Test {
    DeployDSC deployer;
    DecentralizedStableCoin dsc;
    DSCEngine engine;
    HelperConfig config;
    address ethUsdPriceFeed;
    address btcUsdPriceFeed;
    address weth;
    address wbtc;

    address public USER = makeAddr("user");
    address public LIQUIDATOR = makeAddr("liquidator");
    uint256 public constant AMOUNT_COLLATERAL = 10 ether;
    uint256 public constant STARTING_ERC20_BALANCE = 10 ether;
    uint256 constant ETH_USD_PRICE = 2000e8;

    function setUp() public {
        deployer = new DeployDSC();
        (dsc, engine, config) = deployer.run();
        (ethUsdPriceFeed, btcUsdPriceFeed, weth, ,) = config.activeNetworkConfig();
        ERC20Mock(weth).mint(USER, STARTING_ERC20_BALANCE);
    }

    /*//////////////////////////////////////////////////////////////
                        CONSTRUCTOR TESTS                         
    //////////////////////////////////////////////////////////////*/
    address[] public tokenAddresses;
    address[] public priceFeedAddresses;

    function testRevertsIfTokenLengthDoesntMatchPriceFeedLength() public{
        tokenAddresses.push(weth);
        priceFeedAddresses.push(ethUsdPriceFeed);
        priceFeedAddresses.push(btcUsdPriceFeed);

        vm.expectRevert(DSCEngine.DSCEngine__TokenAddressesAndPriceFeedAddressesMustBeSameLength.selector);
        new DSCEngine(tokenAddresses, priceFeedAddresses, address(dsc));
    }

    /*//////////////////////////////////////////////////////////////
                        PRICE FEED TESTS                            
    //////////////////////////////////////////////////////////////*/

    function testGetUsdValue() public view {
        uint256 ethAmount = 15e18;
        uint256 expectedUsd = 30000e18;
        uint256 actualUsd = engine.getUsdValue(weth, ethAmount);
        assertEq(expectedUsd, actualUsd);
    }

    function testGetTokenAmountFromUsd() public view {
        uint256 usdAmount = 100 ether;
        uint256 expectedWeth = 0.05 ether;
        uint256 actualWeth = engine.getTokenAmountFromUsd(weth, usdAmount);
        assertEq(expectedWeth, actualWeth);
    }

    /*//////////////////////////////////////////////////////////////
                     DEPOSIT COLLATERAL TESTS                     
    //////////////////////////////////////////////////////////////*/

    function testRevertsIfCollateralZero() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(engine), AMOUNT_COLLATERAL);

        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZeroCollateral.selector);
        engine.depositCollateral(weth, 0);
        vm.stopPrank();
    }

    function testRevertsWithUnapprovedCollateral() public {
        ERC20Mock funToken = new ERC20Mock("FUNNY", "FUN", USER, AMOUNT_COLLATERAL);
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__TokenNotAllowed.selector);
        engine.depositCollateral(address(funToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    modifier depositedCollateral() {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(engine), AMOUNT_COLLATERAL);
        engine.depositCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
        _;
    }

    function testCanDepositCollateralAndGetAccountInfo() public depositedCollateral {
        (uint256 totalDSCMinted, uint256 collateralValueInUsd) = engine.getAccountInformation(USER);
        uint256 expectedTotalDSCMinted = 0;
        uint256 expectedDepositAmount = engine.getTokenAmountFromUsd(weth, collateralValueInUsd);

        assertEq(totalDSCMinted, expectedTotalDSCMinted);
        assertEq(AMOUNT_COLLATERAL, expectedDepositAmount);
    }

    /*//////////////////////////////////////////////////////////////
                     REDEEM COLLATERAL TESTS                     
    //////////////////////////////////////////////////////////////*/

    function testRedeemCollateralRevertsIfAmountZero() public {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZeroCollateral.selector);
        engine.redeemCollateral(weth, 0);
        vm.stopPrank();
    }

    function testRedeemCollateralRevertsIfTokenNotAllowed() public depositedCollateral {
        ERC20Mock funnyToken = new ERC20Mock("FUNNY", "FUN", USER, AMOUNT_COLLATERAL);
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__TokenNotAllowed.selector);
        engine.redeemCollateral(address(funnyToken), AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    function testRedeemCollateralRevertsIfHealthFactorBreaks() public depositedCollateral {
        vm.startPrank(USER);
        engine.mintDSC(AMOUNT_COLLATERAL); // mint debt first
        vm.expectRevert(abi.encodeWithSelector(DSCEngine.DSCEngine__HealthFactorIsBroken.selector, 0));
        engine.redeemCollateral(weth, AMOUNT_COLLATERAL);
        vm.stopPrank();
    }

    function testCanRedeemCollateralIfHealthFactorOk() public depositedCollateral {
        uint256 collateralBefore = ERC20Mock(weth).balanceOf(USER);

        vm.startPrank(USER);
        engine.redeemCollateral(weth, 0.5 ether);
        vm.stopPrank();

        uint256 collateralAfter = ERC20Mock(weth).balanceOf(USER);
        assertEq(collateralAfter, collateralBefore + 0.5 ether);
    }

    function testRedeemCollateralUpdatesAccounting() public depositedCollateral {
        (uint256 totalMintedBefore, uint256 collateralValueBefore) = engine.getAccountInformation(USER);

        vm.startPrank(USER);
        engine.redeemCollateral(weth, 0.5 ether);
        vm.stopPrank();

        (uint256 totalMintedAfter, uint256 collateralValueAfter) = engine.getAccountInformation(USER);

        assertEq(totalMintedBefore, totalMintedAfter); // no debt change
        assertLt(collateralValueAfter, collateralValueBefore); // collateral decreased
    }

    /*//////////////////////////////////////////////////////////////
                          MINT DSC TESTS                           
    //////////////////////////////////////////////////////////////*/

    function testMintRevertsIfZeroAmount() public {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZeroCollateral.selector); 
        engine.mintDSC(0);
        vm.stopPrank();
    } 

    function testMintIncreasesTotalSupply() public depositedCollateral{
        uint256 initialTotalSupply = dsc.totalSupply();
        vm.startPrank(USER);
        engine.mintDSC(AMOUNT_COLLATERAL);
        vm.stopPrank();
        assertEq(dsc.totalSupply(), initialTotalSupply + AMOUNT_COLLATERAL);
    }

    function testMintUpdatesAccountInfo() public depositedCollateral {
        (uint256 totalMintedBefore, ) = engine.getAccountInformation(USER);
        vm.startPrank(USER);
        engine.mintDSC(AMOUNT_COLLATERAL);
        vm.stopPrank();
        (uint256 totalMintedAfter, ) = engine.getAccountInformation(USER);
        assertEq(totalMintedAfter, totalMintedBefore + AMOUNT_COLLATERAL);
    }

    function testMintUpdatesDebtMapping() public {
        vm.startPrank(USER);
        ERC20Mock(weth).approve(address(engine), 10 ether);
        engine.depositCollateral(weth, 10 ether);

        engine.mintDSC(50 ether);
        (uint256 totalMinted, ) = engine.getAccountInformation(USER);
        assertEq(totalMinted, 50 ether);
        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                          MODIFIER TESTS                          
    ////////////////////////////////////////////////////////////////*/

    function testDepositCollateralRevertsIfZeroAmount() public {
        vm.startPrank(USER);
        vm.expectRevert(DSCEngine.DSCEngine__NeedsMoreThanZeroCollateral.selector);
        engine.depositCollateral(weth, 0); // should revert
        vm.stopPrank();
    }


    function testLiquidatorGetsBonusCollateral() public depositedCollateral {
         // Force user undercollateralized
        vm.startPrank(USER);
        engine.mintDSC(AMOUNT_COLLATERAL * 2);
        vm.stopPrank();

        vm.startPrank(LIQUIDATOR);
        engine.mintDSC(100 ether);
        dsc.approve(address(engine), 100 ether);

        uint256 collateralBefore = ERC20Mock(weth).balanceOf(LIQUIDATOR);

        engine.liquidate(weth, USER, 10 ether);

        uint256 collateralAfter = ERC20Mock(weth).balanceOf(LIQUIDATOR);

        assertGt(collateralAfter - collateralBefore, 0); // got some bonus collateral
    }


// function testLiquidatorGetsBonusCollateral2() public {
//     vm.startPrank(USER);
//     ERC20Mock(weth).approve(address(engine), 10 ether);
//     engine.depositCollateral(weth, 10 ether);
//     engine.mintDSC(5_000 ether); // safe mint first
//     vm.stopPrank();

//     // 🔻 Step 2: Drop ETH price significantly to make health factor < 1
//     // If your ETH price is 2000e8, dividing by 4 = $500/ETH, 75% crash.
//     MockV3Aggregator(ethUsdPriceFeed).updateAnswer(int256(ETH_USD_PRICE / 4));

//     // 🔹 Step 3: Mint DSC to liquidator so they can repay the debt
//     vm.startPrank(address(engine));
//     dsc.mint(LIQUIDATOR, 2_000 ether);
//     vm.stopPrank();

//     // 🔹 Step 4: Liquidator approves and liquidates
//     vm.startPrank(LIQUIDATOR);
//     dsc.approve(address(engine), 2_000 ether);
//     engine.liquidate(weth, USER, 3_000 ether);
//     vm.stopPrank();

//     // 🔹 Step 5: Check that liquidator received collateral bonus
//     uint256 liquidatorCollateral = ERC20Mock(weth).balanceOf(LIQUIDATOR);
//     console.log("Liquidator received collateral:", liquidatorCollateral);
//     assertGt(liquidatorCollateral, 0, "Liquidator should get bonus collateral");
//     }





} 
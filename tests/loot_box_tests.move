// ============================================================================
// Module: loot_box::loot_box_tests
//
// Comprehensive test suite for the loot box system covering:
//   Test 1 — init_game:      Verify GameConfig + AdminCap creation
//   Test 2 — purchase:       Verify loot box purchase flow
//   Test 3 — open_loot_box:  Verify item minting with mock randomness
//   Test 4 — transfer_item:  Verify item ownership transfer
//   Test 5 — burn_item:      Verify item destruction
//   + Additional tests for weights update & insufficient payment
// ============================================================================

#[test_only]
module loot_box::loot_box_tests {
    use sui::test_scenario::{Self as ts};
    use sui::coin::{Self};
    use sui::sui::SUI;
    use sui::random::{Self};
    use loot_box::loot_box::{Self, GameConfig, AdminCap, LootBox, GameItem};
    use std::string;

    // ===== Test Addresses =====
    const ADMIN: address = @0xAD;
    const PLAYER1: address = @0x1;
    const PLAYER2: address = @0x2;

    // ===== Test Constants =====
    const DEFAULT_PRICE: u64 = 100_000_000; // 0.1 SUI

    // =========================================================================
    // Test 1 — init_game
    // =========================================================================

    #[test]
    /// Verify that init creates a shared GameConfig with correct defaults
    /// and transfers AdminCap to the deployer.
    fun test_init_game() {
        let mut scenario = ts::begin(ADMIN);

        // Transaction 1: Initialize the game
        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        // Transaction 2: Verify GameConfig is shared and has correct defaults
        ts::next_tx(&mut scenario, ADMIN);
        {
            let config = ts::take_shared<GameConfig>(&scenario);

            // Verify default price
            assert!(loot_box::get_price(&config) == DEFAULT_PRICE, 0);

            // Verify default weights [60, 25, 12, 3]
            let weights = loot_box::get_weights(&config);
            assert!(*std::vector::borrow(&weights, 0) == 60, 1);
            assert!(*std::vector::borrow(&weights, 1) == 25, 2);
            assert!(*std::vector::borrow(&weights, 2) == 12, 3);
            assert!(*std::vector::borrow(&weights, 3) == 3, 4);

            // Verify total_sold starts at 0
            assert!(loot_box::get_total_sold(&config) == 0, 5);

            // Verify treasury starts empty
            assert!(loot_box::get_treasury_balance(&config) == 0, 6);

            ts::return_shared(config);
        };

        // Transaction 3: Verify AdminCap was transferred to deployer
        ts::next_tx(&mut scenario, ADMIN);
        {
            let admin_cap = ts::take_from_sender<AdminCap>(&scenario);
            ts::return_to_sender(&scenario, admin_cap);
        };

        ts::end(scenario);
    }

    // =========================================================================
    // Test 2 — purchase_loot_box
    // =========================================================================

    #[test]
    /// Verify that a player can purchase a loot box with sufficient payment,
    /// that total_sold is incremented, and the treasury receives the funds.
    fun test_purchase_loot_box() {
        let mut scenario = ts::begin(ADMIN);

        // Initialize the game
        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        // Player1 purchases a loot box
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let mut config = ts::take_shared<GameConfig>(&scenario);
            let payment = coin::mint_for_testing<SUI>(DEFAULT_PRICE, ts::ctx(&mut scenario));

            loot_box::purchase_loot_box(&mut config, payment, ts::ctx(&mut scenario));

            // Verify total_sold incremented
            assert!(loot_box::get_total_sold(&config) == 1, 0);

            // Verify treasury received the payment
            assert!(loot_box::get_treasury_balance(&config) == DEFAULT_PRICE, 1);

            ts::return_shared(config);
        };

        // Verify LootBox was transferred to Player1
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let loot_box = ts::take_from_sender<LootBox>(&scenario);
            ts::return_to_sender(&scenario, loot_box);
        };

        ts::end(scenario);
    }

    #[test]
    /// Verify that overpayment returns change to the buyer.
    fun test_purchase_with_overpayment() {
        let mut scenario = ts::begin(ADMIN);

        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        // Player1 overpays
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let mut config = ts::take_shared<GameConfig>(&scenario);
            let overpayment = DEFAULT_PRICE + 50_000_000; // 0.15 SUI
            let payment = coin::mint_for_testing<SUI>(overpayment, ts::ctx(&mut scenario));

            loot_box::purchase_loot_box(&mut config, payment, ts::ctx(&mut scenario));

            // Treasury should only have the exact price
            assert!(loot_box::get_treasury_balance(&config) == DEFAULT_PRICE, 0);

            ts::return_shared(config);
        };

        // Verify change coin was returned to Player1
        ts::next_tx(&mut scenario, PLAYER1);
        {
            // Player should have a change coin
            let change_coin = ts::take_from_sender<coin::Coin<SUI>>(&scenario);
            assert!(coin::value(&change_coin) == 50_000_000, 1);
            ts::return_to_sender(&scenario, change_coin);
        };

        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = loot_box::loot_box::E_INSUFFICIENT_PAYMENT)]
    /// Verify that purchase fails with insufficient payment.
    fun test_purchase_insufficient_payment() {
        let mut scenario = ts::begin(ADMIN);

        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        ts::next_tx(&mut scenario, PLAYER1);
        {
            let mut config = ts::take_shared<GameConfig>(&scenario);
            // Pay less than required
            let payment = coin::mint_for_testing<SUI>(50_000_000, ts::ctx(&mut scenario));

            loot_box::purchase_loot_box(&mut config, payment, ts::ctx(&mut scenario));

            ts::return_shared(config);
        };

        ts::end(scenario);
    }

    // =========================================================================
    // Test 3 — open_loot_box (mock randomness)
    // =========================================================================

    #[test]
    /// Verify that opening a loot box creates a GameItem,
    /// consumes the loot box, and the item has valid stats.
    fun test_open_loot_box() {
        let mut scenario = ts::begin(ADMIN);

        // Initialize the game
        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        // Purchase a loot box
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let mut config = ts::take_shared<GameConfig>(&scenario);
            let payment = coin::mint_for_testing<SUI>(DEFAULT_PRICE, ts::ctx(&mut scenario));
            loot_box::purchase_loot_box(&mut config, payment, ts::ctx(&mut scenario));
            ts::return_shared(config);
        };

        // Set up mock randomness
        ts::next_tx(&mut scenario, @0x0);
        {
            random::create_for_testing(ts::ctx(&mut scenario));
        };

        // Open the loot box
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let mut config = ts::take_shared<GameConfig>(&scenario);
            let random_state = ts::take_shared<random::Random>(&scenario);
            let loot_box = ts::take_from_sender<LootBox>(&scenario);

            loot_box::open_loot_box(loot_box, &mut config, &random_state, ts::ctx(&mut scenario));

            ts::return_shared(random_state);
            ts::return_shared(config);
        };

        // Verify GameItem was created and transferred to Player1
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let item = ts::take_from_sender<GameItem>(&scenario);

            // Verify item stats are within valid ranges
            let (name, rarity_tier, power_level) = loot_box::get_item_stats(&item);

            // Rarity must be 0–3
            assert!(rarity_tier <= 3, 0);

            // Power level must be within the valid range for the tier
            if (rarity_tier == 0) {
                assert!(power_level >= 1 && power_level <= 10, 1);
            } else if (rarity_tier == 1) {
                assert!(power_level >= 11 && power_level <= 25, 2);
            } else if (rarity_tier == 2) {
                assert!(power_level >= 26 && power_level <= 40, 3);
            } else {
                assert!(power_level >= 41 && power_level <= 50, 4);
            };

            // Name must be non-empty
            assert!(std::string::length(&name) > 0, 5);

            ts::return_to_sender(&scenario, item);
        };

        // Verify LootBox no longer exists for Player1
        ts::next_tx(&mut scenario, PLAYER1);
        {
            assert!(!ts::has_most_recent_for_sender<LootBox>(&scenario), 6);
        };

        ts::end(scenario);
    }

    // =========================================================================
    // Test 4 — transfer_item
    // =========================================================================

    #[test]
    /// Verify that a GameItem can be transferred to another address.
    fun test_transfer_item() {
        let mut scenario = ts::begin(PLAYER1);

        // Create a test item for Player1
        {
            let item = loot_box::create_test_item(
                string::utf8(b"Iron Sword"),
                0, // Common
                5,
                ts::ctx(&mut scenario)
            );
            sui::transfer::public_transfer(item, PLAYER1);
        };

        // Player1 transfers the item to Player2
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let item = ts::take_from_sender<GameItem>(&scenario);
            loot_box::transfer_item(item, PLAYER2, ts::ctx(&mut scenario));
        };

        // Verify Player2 now owns the item
        ts::next_tx(&mut scenario, PLAYER2);
        {
            let item = ts::take_from_sender<GameItem>(&scenario);
            let (name, rarity, power) = loot_box::get_item_stats(&item);
            assert!(name == string::utf8(b"Iron Sword"), 0);
            assert!(rarity == 0, 1);
            assert!(power == 5, 2);
            ts::return_to_sender(&scenario, item);
        };

        // Verify Player1 no longer owns any GameItem
        ts::next_tx(&mut scenario, PLAYER1);
        {
            assert!(!ts::has_most_recent_for_sender<GameItem>(&scenario), 3);
        };

        ts::end(scenario);
    }

    // =========================================================================
    // Test 5 — burn_item
    // =========================================================================

    #[test]
    /// Verify that burning a GameItem destroys it permanently.
    fun test_burn_item() {
        let mut scenario = ts::begin(PLAYER1);

        // Create a test item
        {
            let item = loot_box::create_test_item(
                string::utf8(b"Wooden Shield"),
                0, // Common
                3,
                ts::ctx(&mut scenario)
            );
            sui::transfer::public_transfer(item, PLAYER1);
        };

        // Burn the item
        ts::next_tx(&mut scenario, PLAYER1);
        {
            let item = ts::take_from_sender<GameItem>(&scenario);
            loot_box::burn_item(item, ts::ctx(&mut scenario));
        };

        // Verify the item no longer exists
        ts::next_tx(&mut scenario, PLAYER1);
        {
            assert!(!ts::has_most_recent_for_sender<GameItem>(&scenario), 0);
        };

        ts::end(scenario);
    }

    // =========================================================================
    // Bonus Tests — Admin weight update
    // =========================================================================

    #[test]
    /// Verify admin can update rarity weights successfully.
    fun test_update_rarity_weights() {
        let mut scenario = ts::begin(ADMIN);

        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        ts::next_tx(&mut scenario, ADMIN);
        {
            let admin_cap = ts::take_from_sender<AdminCap>(&scenario);
            let mut config = ts::take_shared<GameConfig>(&scenario);

            let mut new_weights = std::vector::empty<u8>();
            std::vector::push_back(&mut new_weights, 50);
            std::vector::push_back(&mut new_weights, 30);
            std::vector::push_back(&mut new_weights, 15);
            std::vector::push_back(&mut new_weights, 5);

            loot_box::update_rarity_weights(
                &admin_cap,
                &mut config,
                new_weights,
                ts::ctx(&mut scenario)
            );

            // Verify weights updated
            let weights = loot_box::get_weights(&config);
            assert!(*std::vector::borrow(&weights, 0) == 50, 0);
            assert!(*std::vector::borrow(&weights, 1) == 30, 1);
            assert!(*std::vector::borrow(&weights, 2) == 15, 2);
            assert!(*std::vector::borrow(&weights, 3) == 5, 3);

            ts::return_to_sender(&scenario, admin_cap);
            ts::return_shared(config);
        };

        ts::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = loot_box::loot_box::E_INVALID_WEIGHTS)]
    /// Verify that updating weights with invalid sum fails.
    fun test_update_weights_invalid_sum() {
        let mut scenario = ts::begin(ADMIN);

        {
            loot_box::test_init(ts::ctx(&mut scenario));
        };

        ts::next_tx(&mut scenario, ADMIN);
        {
            let admin_cap = ts::take_from_sender<AdminCap>(&scenario);
            let mut config = ts::take_shared<GameConfig>(&scenario);

            // Weights that don't sum to 100
            let mut bad_weights = std::vector::empty<u8>();
            std::vector::push_back(&mut bad_weights, 50);
            std::vector::push_back(&mut bad_weights, 30);
            std::vector::push_back(&mut bad_weights, 15);
            std::vector::push_back(&mut bad_weights, 10); // sum = 105

            loot_box::update_rarity_weights(
                &admin_cap,
                &mut config,
                bad_weights,
                ts::ctx(&mut scenario)
            );

            ts::return_to_sender(&scenario, admin_cap);
            ts::return_shared(config);
        };

        ts::end(scenario);
    }
}
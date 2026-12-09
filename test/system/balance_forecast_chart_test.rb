require "application_system_test_case"

# What the model and controller tests cannot say: that the Forecast tab loads
# into its frame and the chart actually paints, with the part below zero in
# its own colour and the low point marked.
class BalanceForecastChartTest < ApplicationSystemTestCase
  include EntriesTestHelper

  TODAY = Date.new(2026, 11, 16)

  setup do
    travel_to([ Date.current, TODAY ].max) do
      @user = users(:family_admin)
      @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
      sign_in @user
    end
  end

  test "the forecast tab paints the forecast, its band and the low point below zero" do
    travel_to TODAY do
      account = accounts(:depository)
      Entry.where(account: account).delete_all
      account.update_columns(balance: 800)
      create_transaction(account: account, amount: 1, date: Date.new(2026, 4, 20), name: "First")
      (5..10).each do |month|
        first = Date.new(2026, month, 1)
        create_transaction(account: account, amount: 20 * first.end_of_month.day, date: first + 9, name: "Groceries")
      end
      due(account, "Rent", 900, Date.new(2026, 11, 20))
      due(account, "Salary", -2500, Date.new(2026, 11, 27))

      visit account_path(account, tab: "forecast")

      within "[data-testid='balance-forecast']" do
        assert_selector "[data-controller='balance-forecast-chart'] svg"
        %w[forecast forecast-negative band].each do |key|
          assert find("svg path[data-series='#{key}']", visible: :all)["d"].to_s.start_with?("M"), "#{key} has no geometry"
        end
        assert_not_equal "none", stroke_of("forecast")
        assert_not_equal stroke_of("forecast"), stroke_of("forecast-negative"), "below zero must read in its own colour"
        assert_selector "svg [data-low-point]"
        assert_selector "svg [data-zero-line]", visible: :all
        assert_text "Rent"
      end

      page.save_screenshot(Rails.root.join("tmp/screenshots/balance_forecast.png").to_s) if ENV["SAVE_FORECAST_SCREENSHOT"]

      click_link "60 days"
      assert_selector "[data-testid='balance-forecast'] [aria-current='true']", text: "60 days"
    end
  end

  private
    def stroke_of(key)
      page.evaluate_script("getComputedStyle(document.querySelector(\"svg path[data-series='#{key}']\")).stroke")
    end

    def due(account, name, amount, date)
      series = account.family.recurring_transactions.create!(
        name: name, account: account, amount: amount, currency: "USD", expected_day_of_month: date.day,
        last_occurrence_date: date << 1, next_expected_date: date, status: "active", manual: true
      )
      series.recurring_occurrences.delete_all
      series.recurring_occurrences.create!(family: account.family, original_due_on: date, due_on: date, currency: "USD")
    end
end

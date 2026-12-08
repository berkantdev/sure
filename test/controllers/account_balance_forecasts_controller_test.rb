require "test_helper"

class AccountBalanceForecastsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    travel_to Date.new(2026, 11, 16)

    @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in @user
    @account = accounts(:depository)
    @account.update_columns(balance: 1000)
    ensure_tailwind_build
  end

  test "redirects users without preview access" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))

    get account_balance_forecast_url(@account), headers: frame_headers

    assert_redirected_to root_path
  end

  test "renders the forecast into the tab's frame" do
    series = @account.family.recurring_transactions.create!(
      name: "Rent", account: @account, amount: 1500, currency: "USD", expected_day_of_month: 20,
      last_occurrence_date: Date.new(2026, 10, 20), next_expected_date: Date.new(2026, 11, 20), status: "active", manual: true
    )
    series.recurring_occurrences.delete_all
    series.recurring_occurrences.create!(family: @account.family, original_due_on: Date.new(2026, 11, 20),
                                         due_on: Date.new(2026, 11, 20), currency: "USD")

    get account_balance_forecast_url(@account, days: 45), headers: frame_headers

    assert_response :success
    assert_select "turbo-frame##{ActionView::RecordIdentifier.dom_id(@account, :forecast_tab)}"
    assert_select "[data-controller='balance-forecast-chart']"
    assert_select "[aria-current='true']", text: "45 days"
    assert_select "[data-testid='balance-forecast']", text: /Rent/
    assert_select "[role='alert'], .text-destructive", minimum: 1
  end

  test "a visit outside the frame goes to the account page's tab" do
    get account_balance_forecast_url(@account)

    assert_redirected_to account_path(@account, tab: "forecast")
  end

  test "is not offered for other account types" do
    get account_balance_forecast_url(accounts(:credit_card)), headers: frame_headers

    assert_response :not_found
  end

  test "is not offered for an account the user cannot open" do
    other = accounts(:connected)
    other.account_shares.where(user: @user).delete_all
    other.update_columns(owner_id: users(:family_member).id)

    get account_balance_forecast_url(other), headers: frame_headers

    assert_response :not_found
  end

  test "the account page offers the tab to preview users only" do
    get account_url(@account)
    assert_select "[data-id='forecast'], [data-tab-id='forecast'], button", text: "Forecast"

    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))
    get account_url(@account)
    assert_select "button", text: "Forecast", count: 0
  end

  private
    def frame_headers
      { "Turbo-Frame" => ActionView::RecordIdentifier.dom_id(@account, :forecast_tab) }
    end
end

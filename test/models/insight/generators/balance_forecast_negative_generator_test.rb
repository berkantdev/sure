require "test_helper"

class Insight::Generators::BalanceForecastNegativeGeneratorTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    travel_to Date.new(2026, 11, 16)

    @family = families(:dylan_family)
    # Manual Depository account shared with family_member. Six whole months of
    # everyday spending at 20 a day, and activity yesterday so its balance
    # counts as current.
    @checking = accounts(:depository)
    Entry.where(account: @checking).delete_all
    create_transaction(account: @checking, amount: 1, date: Date.new(2026, 4, 20), name: "First")
    (5..10).each do |month|
      first = Date.new(2026, month, 1)
      create_transaction(account: @checking, amount: 20 * first.end_of_month.day, date: first + 9, name: "Groceries #{month}")
    end
    create_transaction(account: @checking, amount: 1, date: 1.day.ago.to_date, name: "Coffee")
    @checking.update_columns(balance: 1000)
  end

  test "warns when everyday spending takes the account below zero before payday" do
    scheduled("Rent", 600, Date.new(2026, 11, 18))
    scheduled("Salary", -2500, Date.new(2026, 12, 10))

    insight = only_insight

    assert_equal "balance_forecast_negative", insight.insight_type
    assert_equal "high", insight.priority
    assert_equal @checking.id, insight.metadata[:account_id]
    assert_equal "2026-12", insight.metadata[:negative_month]
    assert_equal "balance_forecast_negative:#{@checking.id}:2026-12", insight.dedup_key
    assert_equal "Checking Account may go below zero", insight.title
    # 1000 - 600 - 20 a day: zero after 20 days, below it on day 21.
    assert_equal I18n.l(Date.new(2026, 12, 7)), insight.facts[:negative_on]
    assert_equal "$20.00", insight.facts[:daily_spend]
  end

  test "stays quiet when the account stays above zero" do
    @checking.update_columns(balance: 5000)
    scheduled("Rent", 600, Date.new(2026, 11, 18))

    assert_empty generate
  end

  test "leaves a bill the known flows cannot cover to the bill warning" do
    scheduled("Rent", 1500, Date.new(2026, 11, 20))

    assert_empty generate
    assert_equal 1, Insight::Generators::BillNotCoveredGenerator.new(@family).generate.size
  end

  test "stays quiet without the history to know the everyday spending" do
    Entry.where(account: @checking).where("date < ?", 2.days.ago.to_date).delete_all
    scheduled("Rent", 900, Date.new(2026, 11, 18))
    scheduled("Gym", 50, Date.new(2026, 12, 1))

    assert_empty generate
  end

  test "skips an account whose balance is stale" do
    Entry.where(account: @checking, name: "Coffee").delete_all
    scheduled("Rent", 600, Date.new(2026, 11, 18))

    assert_empty generate
  end

  test "skips an account not every member can see" do
    account_shares(:depository_shared_with_member).destroy!
    scheduled("Rent", 600, Date.new(2026, 11, 18))

    assert_empty generate
  end

  test "the card links to the account's forecast and the push goes out" do
    scheduled("Rent", 600, Date.new(2026, 11, 18))
    generated = only_insight
    insight = @family.insights.create!(
      insight_type: generated.insight_type, priority: generated.priority, title: generated.title,
      body: Insight::BodyWriter.new.write(generated), facts: generated.facts, metadata: generated.metadata,
      currency: generated.currency, period_start: generated.period_start, period_end: generated.period_end,
      dedup_key: generated.dedup_key, status: :active
    )
    user = users(:family_admin)
    user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))

    assert insight.notifies?(user)
    assert_match "Checking Account may go below zero on", insight.body
  end

  private
    def generate
      Insight::Generators::BalanceForecastNegativeGenerator.new(@family).generate
    end

    def only_insight
      insights = generate
      assert_equal 1, insights.size, "expected exactly one insight, got #{insights.map(&:dedup_key)}"
      insights.first
    end

    def scheduled(name, amount, due, account: @checking)
      series = @family.recurring_transactions.create!(
        name: name, account: account, amount: amount, currency: "USD",
        expected_day_of_month: due.day, last_occurrence_date: due << 1, next_expected_date: due,
        status: "active", manual: true
      )
      series.recurring_occurrences.delete_all
      series.recurring_occurrences.create!(family: @family, original_due_on: due, due_on: due, currency: "USD")
    end
end

require "test_helper"

class Account::BalanceForecastTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    travel_to Date.new(2026, 11, 16)

    @family = families(:dylan_family)
    @checking = accounts(:depository)
    Entry.where(account: @checking).delete_all
    @checking.update_columns(balance: 1000)
  end

  test "without history the balance only moves on known dates" do
    scheduled("Rent", 600, Date.new(2026, 11, 20))
    scheduled("Salary", -2000, Date.new(2026, 11, 27))

    forecast = @checking.balance_forecast

    assert_not forecast.spending_included?
    assert_equal 0, forecast.daily_spend
    assert_equal 1000, balance_on(forecast, Date.new(2026, 11, 19))
    assert_equal 400, balance_on(forecast, Date.new(2026, 11, 20))
    assert_equal 2400, forecast.end_balance
    assert_equal [ "Rent", "Salary" ], forecast.events.map(&:name)
    assert_equal [ :bill, :income ], forecast.events.map(&:kind)
  end

  test "everyday spending is spread over every day at the account's median pace" do
    spend_every_month(per_day: 10)

    forecast = @checking.balance_forecast

    assert forecast.spending_included?
    assert_equal 10, forecast.daily_spend
    assert_equal 990, balance_on(forecast, Date.new(2026, 11, 17))
    assert_equal 700, forecast.end_balance
  end

  test "a single expensive month does not set the pace" do
    spend_every_month(per_day: 10)
    create_transaction(account: @checking, amount: 3000, date: Date.new(2026, 8, 12), name: "New laptop")

    assert_equal 10, @checking.balance_forecast.daily_spend
  end

  test "bill payments stay out of the everyday pace and come back on their due date" do
    spend_every_month(per_day: 10)
    bill = create_bill(category: categories(:one), amount: 500, name: "Rent", account: @checking)
    (5..10).each { |month| pay_bill(bill, date: Date.new(2026, month, 1)) }
    expect_bill(bill, due_on: Date.new(2026, 12, 1))

    forecast = @checking.balance_forecast

    assert_equal 10, forecast.daily_spend
    assert_equal 1000 - 10 * 14, balance_on(forecast, Date.new(2026, 11, 30))
    assert_equal 1000 - 10 * 15 - 500, balance_on(forecast, Date.new(2026, 12, 1))
  end

  test "finds the low point and the first day below zero" do
    spend_every_month(per_day: 10)
    scheduled("Rent", 950, Date.new(2026, 11, 20))
    scheduled("Salary", -2000, Date.new(2026, 11, 27))

    forecast = @checking.balance_forecast

    assert_equal Date.new(2026, 11, 26), forecast.low_point.date
    assert_equal(-50, forecast.low_point.balance)
    assert_equal Date.new(2026, 11, 22), forecast.first_negative_on
    assert forecast.negative?
  end

  test "money due out today is already in the balance, money due in today is not" do
    scheduled("Gym", 50, Date.current)
    scheduled("Refund", -30, Date.current)

    forecast = @checking.balance_forecast

    assert_equal [ "Refund" ], forecast.events.map(&:name)
    assert_equal 1030, forecast.points.first.balance
  end

  test "a transfer counts on both of its accounts" do
    savings = accounts(:connected)
    scheduled("To savings", 300, Date.new(2026, 11, 20), destination: savings)

    out = @checking.balance_forecast(accounts: @family.accounts).events.sole
    assert_equal [ :transfer_out, -300 ], [ out.kind, out.amount ]

    into = savings.balance_forecast(accounts: @family.accounts).events.sole
    assert_equal [ :transfer_in, 300 ], [ into.kind, into.amount ]
  end

  # As on the Bills page: a series with an endpoint the viewer cannot open
  # is not theirs to see, in name or amount.
  test "a transfer to an account outside the given ones is left out" do
    scheduled("To private savings", 300, Date.new(2026, 11, 20), destination: accounts(:connected))

    assert_empty @checking.balance_forecast(accounts: @family.accounts.where.not(id: accounts(:connected).id)).events
  end

  test "a partly paid occurrence counts with what remains" do
    occurrence = scheduled("Insurance", 400, Date.new(2026, 11, 25))
    entry = create_transaction(account: @checking, amount: 150, date: Date.current, name: "Insurance part")
    occurrence.allocations.create!(entry: entry, allocated_amount: 150, currency: "USD", source: "user_confirmed")

    assert_equal(-250, @checking.balance_forecast.events.sole.amount)
  end

  test "scheduled entries in the ledger count on their date" do
    create_transaction(account: @checking, amount: 120, date: Date.new(2026, 11, 22), name: "Concert tickets")

    forecast = @checking.balance_forecast

    assert_equal [ :scheduled, -120 ], [ forecast.events.sole.kind, forecast.events.sole.amount ]
    assert_equal 880, forecast.end_balance
  end

  test "occurrences past the horizon are left out" do
    scheduled("Annual fee", 99, Date.new(2026, 12, 20))

    assert_empty @checking.balance_forecast(days: 30).events
    assert_equal 1, @checking.balance_forecast(days: 45).events.size
  end

  test "an unknown horizon falls back to the default" do
    assert_equal 30, @checking.balance_forecast(days: 999).days
  end

  test "the band widens with the days ahead" do
    spend_every_month(per_day: 10)
    create_transaction(account: @checking, amount: 200, date: Date.new(2026, 9, 3), name: "Spiky")

    points = @checking.balance_forecast.points

    assert_equal points.first.balance, points.first.low
    assert points[10].high - points[10].low < points[30].high - points[30].low
  end

  test "spending is left out in another currency than the family's" do
    spend_every_month(per_day: 10)
    @checking.update_columns(currency: "EUR")

    assert_not Account.find(@checking.id).balance_forecast.spending_included?
  end

  private
    def balance_on(forecast, date)
      forecast.points.find { |point| point.date == date }.balance
    end

    # Spending of `per_day` for every day of the six whole months before
    # today, booked once a month, after a first entry in April.
    def spend_every_month(per_day:)
      create_transaction(account: @checking, amount: 1, date: Date.new(2026, 4, 20), name: "First")
      (5..10).each do |month|
        first = Date.new(2026, month, 1)
        create_transaction(account: @checking, amount: per_day * first.end_of_month.day, date: first + 9, name: "Groceries #{month}")
      end
    end

    # One active series with exactly one open occurrence on `due`. Positive
    # amounts leave the account, negative ones arrive in it; a destination
    # makes it a transfer.
    def scheduled(name, amount, due, account: @checking, destination: nil)
      series = @family.recurring_transactions.create!(
        name: name, account: account, destination_account: destination, amount: amount, currency: "USD",
        expected_day_of_month: due.day, last_occurrence_date: due << 1, next_expected_date: due,
        status: "active", manual: true
      )
      series.recurring_occurrences.delete_all
      series.recurring_occurrences.create!(family: @family, original_due_on: due, due_on: due, currency: "USD")
    end
end

# Where a cash account's balance is heading over the next weeks, day by day.
#
# It starts from today's balance and adds what is already known: the open
# occurrences of the account's recurring series (bills and subscriptions out,
# income and transfers in or out) and its scheduled, future-dated entries.
# Between those dates the balance does not stand still: the account's typical
# everyday spending, learned from its own history with the bill payments taken
# out, is spread evenly over every day. That baseline is what puts the low
# point where it really is, usually in the days before payday rather than on
# a bill's date.
#
# The band around the line is how far a month like the past ones could land
# from the median one: the spread of the daily spending, widening with the
# square root of the days ahead.
class Account::BalanceForecast
  HORIZONS = [ 30, 45, 60 ].freeze
  DEFAULT_HORIZON = 30
  HISTORY_MONTHS = 6
  # Less history than this and the median of a month or two says too little
  # about the next one.
  MIN_HISTORY_DAYS = 28
  # How much of the recorded balance the chart shows before today, so the
  # forecast reads as the continuation of a line the visitor recognises.
  PAST_DAYS_SHOWN = 30

  Point = Data.define(:date, :balance, :low, :high)
  # kind: :bill, :income, :transfer_in, :transfer_out or :scheduled
  Event = Data.define(:date, :name, :amount, :kind)

  attr_reader :account, :days, :today

  def self.horizon(value)
    HORIZONS.include?(value.to_i) ? value.to_i : DEFAULT_HORIZON
  end

  # Cash accounts, whose balance is spent from day to day. A card, a loan or
  # an investment moves for other reasons than everyday spending.
  def self.available_for?(account)
    account.accountable_type == "Depository" && account.active?
  end

  # `accounts` are those whose series may be shown: a series moving money to or
  # from an account outside them is left out, in name and in amount, as
  # RecurringTransaction.within_accounts does for the Bills page.
  def initialize(account, days: DEFAULT_HORIZON, today: Date.current, accounts: nil)
    @account = account
    @days = self.class.horizon(days)
    @today = today
    @accounts = accounts || account.family.accounts.accessible_by_all_active_members
  end

  def currency
    account.currency
  end

  def start_balance
    @start_balance ||= account.balance.to_d
  end

  def end_date
    today + days
  end

  # Known money movements in the horizon, in date order.
  def events
    @events ||= (occurrence_events + scheduled_events).sort_by { |event| [ event.date, event.amount ] }
  end

  # Typical everyday spending per day, bills left out: zero when the account
  # has too little history or reports in another currency than the family.
  def daily_spend
    spending_baseline[:daily]
  end

  def spending_included?
    spending_baseline[:included]
  end

  def points
    @points ||= begin
      by_date = events.group_by(&:date)
      balance = start_balance + by_date.fetch(today, []).sum(&:amount)
      spread = spending_baseline[:daily_sd]

      [ Point.new(date: today, balance: balance, low: balance, high: balance) ] +
        (1..days).map do |offset|
          date = today + offset
          balance -= daily_spend
          balance += by_date.fetch(date, []).sum(&:amount)
          half_width = spread * Math.sqrt(offset)
          Point.new(date: date, balance: balance.round(2), low: (balance - half_width).round(2), high: (balance + half_width).round(2))
        end
    end
  end

  def low_point
    points.min_by(&:balance)
  end

  def end_balance
    points.last.balance
  end

  def first_negative_on
    points.find { |point| point.balance.negative? }&.date
  end

  def negative?
    first_negative_on.present?
  end

  def money(amount)
    Money.new(amount, currency)
  end

  # [date, balance] for the recorded days before today.
  def past_balances
    @past_balances ||= account.balances.where(currency: currency, date: (today - PAST_DAYS_SHOWN)...today)
                              .order(:date).pluck(:date, :end_balance)
  end

  # The balance at the end of each day that has events, for the list beside
  # the chart.
  def balance_on(date)
    points.find { |point| point.date == date }&.balance
  end

  private
    attr_reader :accounts

    # Each open occurrence's remaining amount on its effective due date. Money
    # due out today may already be in the balance, so it is left out; money
    # due in today and still open has not arrived and counts from the start.
    # Past-due occurrences are left out as well: paid but unmatched, or still
    # to go, the balance cannot tell (as in BillNotCoveredGenerator).
    def occurrence_events
      upcoming_occurrences.filter_map do |occurrence|
        series = occurrence.recurring_transaction
        remaining = occurrence.remaining_amount.to_d
        next unless remaining.positive? && occurrence.currency == currency

        incoming = if series.transfer?
          series.destination_account_id == account.id
        else
          series.amount.negative?
        end
        next if !incoming && occurrence.effective_due_on == today

        kind = if series.transfer?
          incoming ? :transfer_in : :transfer_out
        else
          incoming ? :income : :bill
        end

        Event.new(date: occurrence.effective_due_on, name: series.display_name, amount: incoming ? remaining : -remaining, kind: kind)
      end
    end

    def upcoming_occurrences
      series = RecurringTransaction.within_accounts(accounts)
                                   .where(family_id: account.family_id, status: :active)
                                   .where("recurring_transactions.account_id = :id OR recurring_transactions.destination_account_id = :id", id: account.id)

      RecurringOccurrence.preload_confirmed_allocated(
        RecurringOccurrence.open_status
                           .where(recurring_transaction_id: series.select(:id))
                           .where("#{RecurringOccurrence::EFFECTIVE_DUE_ON_SQL} BETWEEN ? AND ?", today, end_date)
                           .includes(:recurring_transaction)
                           .to_a
      )
    end

    # Future-dated entries already in the ledger. One that settles a bill
    # shrinks that occurrence's remaining amount, so it is not counted twice.
    def scheduled_events
      account.scheduled_entry_amounts.filter_map do |entry, amount|
        next unless entry.date <= end_date

        Event.new(date: entry.date, name: entry.name, amount: amount.to_d, kind: :scheduled)
      end
    end

    def spending_baseline
      @spending_baseline ||= compute_spending_baseline
    end

    def compute_spending_baseline
      none = { daily: 0.to_d, daily_sd: 0.0, included: false }
      return none unless account.currency == account.family.currency

      first_entry_on = account.entries.excluding_scheduled.minimum(:date)
      return none if first_entry_on.nil?

      window = history_window(first_entry_on)
      return none if window.count < MIN_HISTORY_DAYS

      totals = daily_spending(window)
      daily_values = window.map { |date| totals.fetch(date, 0.to_d) }

      { daily: median_daily_rate(window, totals), daily_sd: standard_deviation(daily_values), included: true }
    end

    # The last complete months the account has whole, up to HISTORY_MONTHS;
    # with none yet, every day since its first entry up to yesterday.
    def history_window(first_entry_on)
      first_whole_month = first_entry_on == first_entry_on.beginning_of_month ? first_entry_on : first_entry_on.next_month.beginning_of_month
      first_day = [ (today << HISTORY_MONTHS).beginning_of_month, first_whole_month ].max
      last_day = today.beginning_of_month - 1

      first_day <= last_day ? first_day..last_day : first_entry_on..(today - 1)
    end

    # Each month's spending per day, and the median of those, so one month
    # with a large purchase does not set the pace for the next.
    def median_daily_rate(window, totals)
      rates = window.group_by(&:beginning_of_month).map do |_, dates|
        dates.sum { |date| totals.fetch(date, 0.to_d) } / dates.size
      end.sort

      middle = rates.size / 2
      (rates.size.odd? ? rates[middle] : (rates[middle - 1] + rates[middle]) / 2).round(2)
    end

    def standard_deviation(values)
      mean = values.sum / values.size
      Math.sqrt(values.sum { |value| (value - mean)**2 } / values.size).to_f
    end

    # Expense per day in the window, as the reports count it (no transfers,
    # card payments or one-off items), without the payments of the family's
    # recurring series: those come back as events on their due dates.
    def daily_spending(window)
      scope = account.family.transactions.visible.excluding_pending.merge(Entry.excluding_scheduled)
                     .where(entries: { account_id: account.id, date: window })
                     .where.not(id: recurring_payment_transaction_ids)

      IncomeStatement::DailyExpenseTotals.new(
        account.family, transactions_scope: scope, date_range: window, included_account_ids: [ account.id ]
      ).call.to_h { |row| [ row.date, row.total.to_d ] }
    end

    def recurring_payment_transaction_ids
      allocated = RecurringAllocation.confirmed
                                     .joins(recurring_occurrence: :recurring_transaction)
                                     .where(recurring_transactions: { family_id: account.family_id })
                                     .where.not(recurring_transactions: { status: "ended" })
                                     .select(:entry_id)

      Entry.where(entryable_type: "Transaction").with_split_children(allocated).select(:entryable_id)
    end
end

# Warns when a cash account's balance forecast (Account::BalanceForecast)
# goes below zero in the next HORIZON_DAYS: its bills, income and transfers on
# their due dates, with its typical everyday spending in between.
#
# BillNotCoveredGenerator already reports a bill its account will not cover
# from the known flows alone. When that is what takes the account below zero
# in its window, this stays quiet, so one shortfall is one card and one push.
# What is left is the case only everyday spending reveals: every bill covered
# on paper, and the account still empty before payday.
class Insight::Generators::BalanceForecastNegativeGenerator < Insight::Generator
  produces "balance_forecast_negative"

  HORIZON_DAYS = 30

  def generate
    accounts = forecast_accounts
    return [] if accounts.empty?

    accounts.filter_map do |account|
      forecast = Account::BalanceForecast.new(account, days: HORIZON_DAYS, accounts: shared_accounts)
      next unless forecast.spending_included? && forecast.negative?
      next if bill_already_reported?(account, forecast)

      build_forecast_insight(account, forecast)
    end
  end

  private
    # The insight names the account to the whole family, so only accounts
    # every active member can see qualify, in the family's currency like the
    # amounts the card formats. A stale balance says nothing about the weeks
    # ahead, so only accounts whose balance is current count, as for bills.
    def forecast_accounts
      candidates = shared_accounts.visible.where(accountable_type: "Depository", currency: family.currency)
                                  .select { |account| Account::BalanceForecast.available_for?(account) }
      return [] if candidates.empty?

      balance_dates = balance_dates_for(candidates)
      cutoff = Date.current - Insight::Generators::BillNotCoveredGenerator::BALANCE_MAX_AGE_DAYS

      candidates.select { |account| balance_dates[account.id].present? && balance_dates[account.id] >= cutoff }
    end

    # The known flows alone go below zero within BillNotCoveredGenerator's
    # window: that generator has the account covered.
    def bill_already_reported?(account, forecast)
      by_date = forecast.events.group_by(&:date)
      balance = forecast.start_balance
      (forecast.today..forecast.today + Insight::Generators::BillNotCoveredGenerator::HORIZON_DAYS).any? do |date|
        balance += by_date.fetch(date, []).sum(&:amount)
        balance.negative?
      end
    end

    def build_forecast_insight(account, forecast)
      low_point = forecast.low_point

      build_insight(
        insight_type: "balance_forecast_negative",
        priority: "high",
        title: I18n.t("insights.titles.balance_forecast_negative", account: account.name),
        template_key: "balance_forecast_negative",
        facts: {
          account: account.name,
          negative_on: I18n.l(forecast.first_negative_on),
          projected_low: format_money(low_point.balance),
          projected_low_date: I18n.l(low_point.date),
          daily_spend: format_money(forecast.daily_spend),
          horizon_days: HORIZON_DAYS
        },
        # The forecast moves with every transaction. Only the account, the
        # month it first goes below zero and a coarse bucket of the low point
        # are material, as in CashFlowWarningGenerator.
        metadata: {
          account_id: account.id,
          negative_month: month_token(forecast.first_negative_on),
          projected_low_bucket: (low_point.balance.round.to_i / 250) * 250
        },
        period: Period.custom(start_date: forecast.today, end_date: forecast.end_date),
        dedup_key: "balance_forecast_negative:#{account.id}:#{month_token(forecast.first_negative_on)}"
      )
    end
end

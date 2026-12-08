module AccountBalanceForecastsHelper
  # The payload balance_forecast_chart_controller.js draws: the recorded
  # balance up to today, the forecast with its band, the known events and
  # every label already translated, so the script formats nothing it would
  # have to localise itself.
  def balance_forecast_chart_data(forecast)
    low_point = forecast.low_point

    {
      currency: forecast.currency,
      locale: I18n.locale.to_s,
      today: forecast.today.iso8601,
      past: forecast.past_balances.map { |date, balance| { date: date.iso8601, balance: balance.to_f } },
      forecast: forecast.points.map do |point|
        { date: point.date.iso8601, balance: point.balance.to_f, low: point.low.to_f, high: point.high.to_f }
      end,
      events: forecast.events.map { |event| { date: event.date.iso8601, name: event.name, amount: event.amount.to_f } },
      low_point: { date: low_point.date.iso8601, balance: low_point.balance.to_f },
      aria_description: t("account_balance_forecasts.show.chart_description",
                          days: forecast.days,
                          low: format_money(forecast.money(low_point.balance)),
                          low_date: l(low_point.date, format: :long),
                          end_balance: format_money(forecast.money(forecast.end_balance))),
      labels: {
        recorded: t("account_balance_forecasts.show.legend.recorded"),
        forecast: t("account_balance_forecasts.show.legend.forecast"),
        range: t("account_balance_forecasts.show.legend.range"),
        low_point: t("account_balance_forecasts.show.chart_low_point"),
        today: t("account_balance_forecasts.show.chart_today"),
        interactive_chart: t("account_balance_forecasts.show.interactive_chart")
      }
    }
  end
end

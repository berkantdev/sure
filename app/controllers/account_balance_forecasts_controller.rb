# The account page's Forecast tab. It loads into its own lazy Turbo frame, so
# the account page does not run the projection for a visitor who never opens
# the tab, and the horizon picker reloads only the frame.
class AccountBalanceForecastsController < ApplicationController
  before_action :require_preview_features!
  before_action :set_account

  def show
    return redirect_to(account_path(@account, tab: "forecast")) unless turbo_frame_request?

    @forecast = @account.balance_forecast(days: params[:days], accounts: Current.user.accessible_accounts)
  end

  private
    def set_account
      @account = Current.user.accessible_accounts.find(params[:account_id])
      raise ActiveRecord::RecordNotFound unless Account::BalanceForecast.available_for?(@account)
    end
end

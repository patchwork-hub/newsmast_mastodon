module NewsmastMastodon::Api::V1::CustomStatuses
  class CustomBoostBotStatusController < ::Api::BaseController
    include Redisable if defined?(Redisable)
    include ::NewsmastMastodon::Concerns::ApiResponseHelper
    include ::NewsmastMastodon::Concerns::ClientCredentialsAuthentication

    before_action :require_curator!

    RESULTS_LIMIT = 20

    def add_custom_boost_bot_status
      @status_url = params[:status_url]
      return render json: { error: "Status URL is required" }, status: :bad_request unless @status_url.present?

      @search = Search.new(search_results)

      if @search.statuses.any?
        NewsmastMastodon::CustomTimelineService.new.add_custom_public_status(@search.statuses.first.id)
        render json: @search, serializer: REST::SearchSerializer
      else
        render json: { error: "No status found" }, status: :not_found
      end
    end

    def remove_custom_boost_bot_status
      status_id = params[:status_id]
      return render json: { error: "Status ID is required" }, status: :bad_request unless status_id.present?

      status = Status.find(status_id)
      return render json: { error: "Status not found" }, status: :not_found unless status.present?

      NewsmastMastodon::CustomTimelineService.new.remove_custom_public_status(status_id)
      render json: { message: "Status removed from custom boost bot timeline" }
    end

    private

    def search_results
      SearchService.new.call(
        params[:status_url],
        current_account,
        limit_param(RESULTS_LIMIT),
        combined_search_params
      )
    end

    def combined_search_params
      search_params.merge(
        resolve: true,
        exclude_unreviewed: truthy_param?(:exclude_unreviewed),
        following: truthy_param?(:following)
      )
    end

    def search_params
      params.permit(:type, :offset, :min_id, :max_id, :account_id, :following)
    end

    # Anyone can register an app, and any user can own one. So the owner also has
    # to be somebody who may decide what people see in Mastodon's trends.
    def require_curator!
      authenticate_client_owner!
      render_forbidden unless performed? || @client_owner_account.user.can?(:manage_taxonomies)
      return unless response.forbidden?

      # The server that calls (CustomBoostBotService) ignores the answer.
      Rails.logger.warn("Custom boost bot: refused the app #{params[:client_id].to_s.inspect}. Its owner has to be an active user with the permission \"Manage Taxonomies\".")
    end
  end
end

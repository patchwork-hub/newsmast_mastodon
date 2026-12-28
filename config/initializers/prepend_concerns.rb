# frozen_string_literal: true

# Wire engine concerns and overrides into host Mastodon classes during reload.
Rails.application.config.to_prepare do
  # Only enforce the host installation guard when booting a real Mastodon host app.
  if Object.const_defined?("Mastodon::Version")
    NewsmastMastodon::InstallationGuard.ensure_installed!(rails_root: Rails.root)
  end

  # Skip when running in the dummy app (Mastodon host classes not present)
  next unless defined?(Account)

  if defined?(SiteUpload) && !%i[mail_header_logo mail_footer_logo].all? { |var| SiteUpload::STYLES.key?(var) }
    site_upload_styles = SiteUpload::STYLES.merge(mail_header_logo: {}, mail_footer_logo: {}).freeze
    SiteUpload.send(:remove_const, :STYLES)
    SiteUpload.const_set(:STYLES, site_upload_styles)
  end

  # --- Accounts / User ---
  Account.include(NewsmastMastodon::Concerns::AccountConcern)
  Account.include(NewsmastMastodon::Concerns::AccountSearchConcern)
  User.include(NewsmastMastodon::Concerns::OverrideChangedPassword)
  User.include(NewsmastMastodon::Concerns::UserConcern)
  User.prepend(NewsmastMastodon::Concerns::OverridePrepareNewUser)
  User::HasSettings.prepend(NewsmastMastodon::Concerns::UserSettingExtend)

  if NewsmastMastodon::Camfed::Config.issuer.present?
    User.singleton_class.prepend(NewsmastMastodon::Camfed::OmniauthableExtension)
  end

  if defined?(Auth::OmniauthCallbacksController) && NewsmastMastodon::Camfed::Config.issuer.present?
    Auth::OmniauthCallbacksController.prepend(NewsmastMastodon::Concerns::CamfedOmniauthCallbacksExtension)
  end

  if defined?(Auth::SessionsController) && NewsmastMastodon::Camfed::Config.web_logout_enabled?
    Auth::SessionsController.prepend(NewsmastMastodon::Concerns::CamfedCognitoLogout)
  end

  # --- Status / Feed / Notification / MediaAttachment / Tag ---
  Status.include(NewsmastMastodon::Concerns::StatusConcern)
  PreviewCardsStatus.include(NewsmastMastodon::Concerns::PreviewCardsStatusConcern)
  Feed.prepend(NewsmastMastodon::Concerns::FeedConcern)
  PublicFeed.prepend(NewsmastMastodon::Concerns::PublicFeedConcern)
  FeedManager.include(NewsmastMastodon::Concerns::FeedManagerConcern)
  FanOutOnWriteService.include(NewsmastMastodon::Concerns::FanOutOnWriteConcern)
  Tag.prepend(NewsmastMastodon::Concerns::TagConcern)
  Notification.prepend(NewsmastMastodon::Concerns::NotificationConcern)
  MediaAttachment.include(NewsmastMastodon::Concerns::MediaAttachmentConcern)

  # --- Local-only posts stay on this server ---
  StatusPolicy.prepend(NewsmastMastodon::Overrides::LocalOnly::StatusPolicyExtension)
  AccountsController.prepend(NewsmastMastodon::Overrides::LocalOnly::AccountsControllerExtension)
  Api::OEmbedController.prepend(NewsmastMastodon::Overrides::LocalOnly::OEmbedControllerExtension)
  ActivityPub::RepliesController.prepend(NewsmastMastodon::Overrides::LocalOnly::RepliesControllerExtension)
  ActivityPub::CollectionsController.prepend(NewsmastMastodon::Overrides::LocalOnly::CollectionsControllerExtension)
  ActivityPub::DistributionWorker.prepend(NewsmastMastodon::Overrides::LocalOnly::DistributionWorkerExtension)
  ActivityPub::StatusUpdateDistributionWorker.prepend(NewsmastMastodon::Overrides::LocalOnly::DistributionWorkerExtension)
  ActivityPub::DistributePollUpdateWorker.prepend(NewsmastMastodon::Overrides::LocalOnly::DistributionWorkerExtension)
  ActivityPub::QuoteRequestWorker.prepend(NewsmastMastodon::Overrides::LocalOnly::QuoteRequestWorkerExtension)
  RemoveStatusService.prepend(NewsmastMastodon::Overrides::LocalOnly::RemoveStatusServiceExtension)
  RevokeQuoteService.prepend(NewsmastMastodon::Overrides::LocalOnly::RevokeQuoteServiceExtension)
  Api::V1::Statuses::PinsController.prepend(NewsmastMastodon::Overrides::LocalOnly::PinsControllerExtension)
  AnnualReport::TopStatuses.prepend(NewsmastMastodon::Overrides::LocalOnly::TopStatusesExtension)
  AnnualReportsPresenter.prepend(NewsmastMastodon::Overrides::LocalOnly::AnnualReportsPresenterExtension)

  # --- ActivityPub relay interception ---
  ActivityPub::Activity::Create.prepend(NewsmastMastodon::Overrides::ActivityCreateRelayExtension)

  # --- Service overrides ---
  SearchService.prepend(NewsmastMastodon::Overrides::SearchServiceExtension)
  AccountSearchService.prepend(NewsmastMastodon::Overrides::AccountSearchServiceExtension)
  Importer::AccountsIndexImporter.prepend(NewsmastMastodon::Overrides::AccountsIndexImporterExtension)
  NotifyService.prepend(NewsmastMastodon::Overrides::NotifyServiceExtension)
  AppSignUpService.prepend(NewsmastMastodon::Overrides::AppSignUpServiceExtension)
  RemoveStatusService.prepend(NewsmastMastodon::Overrides::RemoveStatusServiceExtension)
  BatchedRemoveStatusService.prepend(NewsmastMastodon::Overrides::BatchedRemoveStatusServiceExtension)
  PostStatusService.prepend(NewsmastMastodon::Overrides::PostStatusServiceExtension)
  PostStatusService.prepend(NewsmastMastodon::Concerns::DraftStatusService)
  ReblogService.prepend(NewsmastMastodon::Overrides::ReblogServiceExtension)
  UpdateStatusService.prepend(NewsmastMastodon::Overrides::UpdateStatusServiceExtension)
  ActivityPub::ProcessStatusUpdateService.prepend(NewsmastMastodon::Overrides::ProcessStatusUpdateServiceExtension)
  ProcessHashtagsService.prepend(NewsmastMastodon::Concerns::ProcessHashtagsServiceExtension)

  # --- Serializer / Validator overrides ---
  REST::CredentialAccountSerializer.prepend(Overrides::CredentialAccountSerializer)
  # AMS copies attributes into subclasses when they are defined, so add the
  # owner attribute to each one, subclasses first: once the parent includes the
  # concern, ActiveSupport::Concern skips its `included` block for subclasses.
  # PartialAccountSerializer is intentionally trimmed.
  [ REST::CredentialAccountSerializer, REST::MutedAccountSerializer, REST::AccountSerializer ].each do |serializer|
    serializer.include(Overrides::AccountOwnerSerializerExtension)
  end
  REST::StatusSerializer.include(LocalOnlyPosts::StatusSerializerExtension)
  REST::V1::InstanceSerializer.prepend(LongPost::InstanceSerializerExtension)
  REST::InstanceSerializer.prepend(LongPost::InstanceSerializerExtension)
  StatusLengthValidator.prepend(LongPost::StatusLengthValidatorPatch)
  DisallowedHashtagsValidator.prepend(NewsmastMastodon::Overrides::DisallowedHashtagsValidatorExtension)

  # --- Filter / Controller overrides ---
  AccountStatusesFilter.prepend(NewsmastMastodon::Overrides::ExtendedAccountStatusesFilter)

  Api::V1::AccountsController.prepend(NewsmastMastodon::Concerns::AccountsCreation)
  Api::V1::Accounts::CredentialsController.prepend(NewsmastMastodon::Concerns::AccountsUpdate)
  Api::V1::StatusesController.prepend(NewsmastMastodon::Api::V1::StatusesControllerExtension)
  Api::V1::Statuses::ContextsController.prepend(NewsmastMastodon::Overrides::ContextsControllerExtension)
  Api::V1::Accounts::StatusesController.prepend(NewsmastMastodon::Overrides::AccountStatusesControllerExtension)
  Api::V1::ScheduledStatusesController.prepend(NewsmastMastodon::Overrides::ScheduledStatusesController)
  Api::V1::NotificationsController.prepend(NewsmastMastodon::Overrides::NotificationV1ExtendedController)
  Api::V2::NotificationsController.prepend(NewsmastMastodon::Overrides::NotificationExtendedController)
  Api::V1::Timelines::HomeController.prepend(NewsmastMastodon::Overrides::HomeExtendedTimeline)
  Api::V1::Timelines::PublicController.prepend(NewsmastMastodon::Overrides::PublicExtendedTimeline)
  Api::V1::Timelines::ListController.prepend(NewsmastMastodon::Overrides::ListTimelineControllerExtension)
  Api::V1::Timelines::TagController.prepend(NewsmastMastodon::Overrides::TagTimelineControllerExtension)
  Api::V1::BookmarksController.prepend(NewsmastMastodon::Overrides::BookmarksControllerExtension)
  Api::V1::Trends::StatusesController.prepend(NewsmastMastodon::Overrides::TrendsStatusesControllerExtension)
  Api::V2::SearchController.prepend(NewsmastMastodon::Concerns::SearchControllerExtension)

  Auth::TokensController.prepend(NewsmastMastodon::Concerns::CustomAuthenticationBehavior) if Object.const_defined?("Auth::TokensController")
  OAuth::TokensController.prepend(NewsmastMastodon::Concerns::CustomAuthenticationBehavior) if Object.const_defined?("OAuth::TokensController")
  Auth::SessionsController.prepend(NewsmastMastodon::Concerns::CustomSessionBehavior) if Object.const_defined?("Auth::SessionsController")

  # --- Chewy index overrides ---
  # Replace Mastodon's core Chewy index classes with the engine's own
  # namespaced definitions. This lets downstream Mastodon hosts use the
  # upstream index files verbatim while the gem supplies fork-specific scope
  # changes (e.g. excluding banned accounts/statuses) at runtime.
  # if defined?(Chewy::Index)
  #   [
  #     [ "AccountsIndex", NewsmastMastodon::AccountsIndex ],
  #     [ "StatusesIndex", NewsmastMastodon::StatusesIndex ],
  #     [ "PublicStatusesIndex", NewsmastMastodon::PublicStatusesIndex ]
  #   ].each do |host_name, gem_class|
  #     next unless Object.const_defined?(host_name)
  #     next if Object.const_get(host_name) == gem_class

  #     Object.send(:remove_const, host_name)
  #     Object.const_set(host_name, gem_class)
  #   end
  # end

  # --- Admin controllers: require authentication ---
  # Must run before upstream's `require_moderator_or_admin_permissions`
  # (Admin::BaseController, Mastodon >= 4.6.7 / GHSA-62j4-hvj7-px3f), otherwise
  # anonymous visitors get a bare 403 instead of the sign-in redirect.
  [ Admin::DashboardController, Admin::ReportsController ].each do |controller|
    controller.class_eval do
      prepend_before_action :authenticate_user!
    end
  end
end

# Mastodon's hashtag index, without the hashtags that are too long for a search
# server: see NewsmastMastodon::Concerns::TagConcern. It is changed when it is
# loaded, because reading its scope needs a database.
Rails.autoloaders.main.on_load("TagsIndex") do |index, _path|
  index.adapter = index.adapter.class.new(Tag.listable.indexable)
end

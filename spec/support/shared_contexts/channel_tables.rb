# frozen_string_literal: true

# The tables of the channels, as the dashboard (patchwork_dashboard) creates
# them. The gem has no migration for them, so a server without the dashboard
# doesn't have them. The rollback after each example removes them again.
RSpec.shared_context "with the channel tables" do
  channel_models = %w[Community CommunityAdmin CommunityFilterKeyword CommunityPostType ContentType]

  before do
    require_host!
    connection = ActiveRecord::Base.connection
    connection.create_table(:patchwork_communities) do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.integer :visibility
      t.string :channel_type, default: "channel", null: false
      t.integer :post_visibility, default: 2, null: false
      t.boolean :no_boost_channel, default: false
      t.datetime :deleted_at
      %i[logo_image avatar_image banner_image].each do |image|
        t.string :"#{image}_file_name"
        t.string :"#{image}_content_type"
        t.bigint :"#{image}_file_size"
        t.datetime :"#{image}_updated_at"
      end
      t.timestamps
    end
    connection.create_table(:patchwork_communities_admins) do |t|
      t.bigint :patchwork_community_id
      t.bigint :account_id
      t.string :display_name
      t.string :email
      t.string :username
      t.string :password
      t.string :role
      t.boolean :is_boost_bot, default: false, null: false
      t.integer :account_status, default: 0, null: false
      t.timestamps
    end
    connection.create_table(:patchwork_content_types) do |t|
      t.string :channel_type, null: false
      t.string :custom_condition
      t.bigint :patchwork_community_id, null: false
      t.timestamps
    end
    connection.create_table(:patchwork_community_post_types) do |t|
      t.bigint :patchwork_community_id, null: false
      t.boolean :posts, :reposts, :replies, default: false, null: false
      t.timestamps
    end
    connection.create_table(:patchwork_communities_filter_keywords) do |t|
      t.bigint :patchwork_community_id
      t.string :keyword, null: false
      t.boolean :is_filter_hashtag, default: false, null: false
      t.string :filter_type, default: "filter_out", null: false
      t.timestamps
    end
    channel_models.each { |name| NewsmastMastodon.const_get(name).reset_column_information }
  end

  after { channel_models.each { |name| NewsmastMastodon.const_get(name).reset_column_information } if host_environment? }

  def host_environment? = Object.const_defined?(:HOST_ENVIRONMENT_LOADED) && HOST_ENVIRONMENT_LOADED

  # A channel and the account that boosts for it.
  def create_channel(type = :custom_channel, condition: :or_condition, post_types: { posts: true }, admin: {}, **attributes)
    user = Fabricate(:user).tap { |one| one.update_columns(approved: true) }
    name = "Channel #{SecureRandom.hex(4)}"
    channel = NewsmastMastodon::Community.create!(name: name, slug: name.parameterize, visibility: :public_access, **attributes)
    NewsmastMastodon::ContentType.create!(community: channel, channel_type: type, custom_condition: condition)
    NewsmastMastodon::CommunityPostType.create!(community: channel, **post_types)
    NewsmastMastodon::CommunityAdmin.create!(community: channel, account: user.account, username: user.account.username, is_boost_bot: true, account_status: :active, **admin)
    [ channel, user.account ]
  end
end

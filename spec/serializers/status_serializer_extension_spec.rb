# frozen_string_literal: true

require "rails_helper"
require File.expand_path("../../app/serializers/local_only_posts/status_serializer_extension", __dir__)

RSpec.describe LocalOnlyPosts::StatusSerializerExtension, type: :serializer do
  let(:status) { Fabricate(:status, local_only: true) }

  def serialize(status, viewer: nil, **options)
    ActiveModelSerializers::SerializableResource.new(
      status, serializer: REST::StatusSerializer, scope: viewer, scope_name: :current_user, **options
    ).as_json
  end

  it "includes :local_only field in status JSON" do
    require_host!

    expect(serialize(status)[:local_only]).to be(true)
  end

  it "includes :local_only for a quoted post too" do
    require_host!

    quote = Fabricate(:quote, status: Fabricate(:status), quoted_status: status, state: :accepted)

    expect(serialize(quote.status.reload, viewer: Fabricate(:user)).dig(:quote, :quoted_status, :local_only)).to be(true)
  end

  it "leaves out a quoted local-only post for visitors who aren't signed in" do
    require_host!

    quote = Fabricate(:quote, status: Fabricate(:status), quoted_status: status, state: :accepted)

    expect(serialize(quote.status.reload)[:quote]).to include(state: "unauthorized", quoted_status: nil)
  end

  it "adds the fields to subclasses that exist already" do
    parent = Class.new do
      def self.added = @added ||= []
      def self.attributes(*names) = added.concat(names)
      def self.attribute(name, **) = added << name
    end
    child = Class.new(parent)

    parent.include(described_class)

    expect([ parent.added, child.added ]).to all(eq(%i[local_only patchwork_post_reactions]))
  end

  it "omits :patchwork_post_reactions unless requested" do
    require_host!

    expect(serialize(status)).not_to have_key(:patchwork_post_reactions)
  end

  it "includes :patchwork_post_reactions when requested" do
    require_host!

    reactions = { status.id => [ { name: "heart", count: 2 } ] }
    json = serialize(status, include_patchwork_post_reactions: true, patchwork_post_reactions: reactions)

    expect(json[:patchwork_post_reactions]).to eq([ { name: "heart", count: 2 } ])
  end
end

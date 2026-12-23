# frozen_string_literal: true

module LocalOnlyPosts::StatusSerializerExtension
  extend ActiveSupport::Concern

  included do
    # Subclasses copy the attributes when they are created. The one for quoted
    # posts (REST::ShallowStatusSerializer) exists before this runs, because
    # StatusSerializer refers to it, so add them there too.
    [ self, *descendants ].each do |serializer|
      serializer.attributes :local_only
      serializer.attribute :patchwork_post_reactions, if: :include_patchwork_post_reactions?
    end
  end

  def include_patchwork_post_reactions?
    instance_options[:include_patchwork_post_reactions] == true
  end

  def patchwork_post_reactions
    instance_options[:patchwork_post_reactions]&.fetch(object.id, []) || []
  end
end

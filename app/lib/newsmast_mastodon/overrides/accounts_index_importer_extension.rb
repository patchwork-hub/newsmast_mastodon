# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    # `tootctl search deploy` picks the accounts to import itself and doesn't
    # use AccountsIndex's scope, so the scope's banned filter alone would let
    # every deployment put banned accounts back into search.
    module AccountsIndexImporterExtension
      private

      def scope
        super.without_banned
      end
    end
  end
end

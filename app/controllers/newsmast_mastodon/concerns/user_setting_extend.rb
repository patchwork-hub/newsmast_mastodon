# frozen_string_literal: true

# The account of a group channel posts and boosts with the visibility that is
# set for the channel in the dashboard. Everybody else keeps their own setting.
module NewsmastMastodon::Concerns::UserSettingExtend
  def setting_default_privacy
    NewsmastMastodon::Community.default_privacy(self) || super
  end
end

# frozen_string_literal: true

# The human owner of a brand/organization account ("Only Humans").
class CreatePatchworkAccountOwners < ActiveRecord::Migration[8.0]
  def change
    create_table :patchwork_account_owners, if_not_exists: true do |t|
      t.references :account, null: false, index: { unique: true },
                             foreign_key: { to_table: :accounts, on_delete: :cascade, validate: false }
      t.string :first_name
      t.string :last_name
      t.boolean :authenticated_owner, default: false, null: false
      t.datetime :authenticated_at
      t.timestamps
    end
  end
end

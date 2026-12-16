class CreateBouncedMailAddressLogs < ActiveRecord::Migration[6.1]
  def change
    create_table :bounced_mail_address_logs do |t|
      t.string :email, null: false
      t.string :event, null: false
      t.string :actor, null: false
      t.text :details
      t.datetime :created_at, null: false
      t.index :email
      t.index :created_at
    end
  end
end

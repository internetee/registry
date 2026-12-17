class RenameDirectoReservationProductNameSetting < ActiveRecord::Migration[6.1]
  OLD_CODE = 'directo_reservation_product_name'.freeze
  NEW_CODE = 'directo_business_registry_reservation_product_code'.freeze

  # The admin shows the humanized code, so it has to say which invoices the Directo product code is for
  def up
    SettingEntry.where(code: OLD_CODE).update_all(code: NEW_CODE)
  end

  def down
    SettingEntry.where(code: NEW_CODE).update_all(code: OLD_CODE)
  end
end

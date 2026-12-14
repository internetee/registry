module Actions
  class DomainUpdate # rubocop:disable Metrics/ClassLength
    attr_reader :domain, :params, :bypass_verify

    def initialize(domain, params, bypass_verify)
      @domain = domain
      @params = params
      @bypass_verify = bypass_verify
      @changes_registrant = false
      @dispute_validated = false
    end

    def call
      validate_domain_integrity
      assign_new_registrant if params[:registrant]
      assign_relational_modifications
      assign_requested_statuses

      ::Actions::BaseAction.maybe_attach_legal_doc(domain, params[:legal_document])

      ask_registrant_verification
      maybe_validate_phone_number

      commit
    end

    def assign_relational_modifications
      assign_nameserver_modifications if params[:nameservers]
      assign_dnssec_modifications if params[:dns_keys]
      return unless params[:contacts]

      assign_admin_contact_changes
      assign_tech_contact_changes
      check_for_cross_role_duplicates
    end

    def check_for_same_contacts(contacts, contact_type)
      return if contacts.uniq.count == contacts.count

      domain.add_epp_error('2306', contact_type, nil, %i[domain_contacts invalid])
    end

    def check_for_cross_role_duplicates
      @removed_duplicates = []
      registrant_contact = domain.registrant
      return true unless registrant_contact

      current_admin_contacts = domain.admin_domain_contacts.map { |dc| { contact_id: dc.contact_id, contact_code: dc.contact.code } }
      current_tech_contacts = domain.tech_domain_contacts.map { |dc| { contact_id: dc.contact_id, contact_code: dc.contact.code } }

      updated_admin_contacts = remove_duplicate_contacts(current_admin_contacts, registrant_contact, 'admin')

      updated_tech_contacts = remove_duplicate_contacts(current_tech_contacts, registrant_contact, 'tech')

      if updated_admin_contacts.present?
        updated_admin_contacts.each do |admin_hash|
          admin_contact_object = Contact.find_by(id: admin_hash[:contact_id])
          next unless admin_contact_object
          updated_tech_contacts = remove_duplicate_contacts(updated_tech_contacts, admin_contact_object, 'tech')
        end
      end

      admin_ids_after_filtering = updated_admin_contacts.map { |c| c[:contact_id] }
      current_admin_ids_from_map = current_admin_contacts.map { |c| c[:contact_id] }
      domain.admin_contact_ids = admin_ids_after_filtering if admin_ids_after_filtering.sort != current_admin_ids_from_map.sort

      tech_ids_after_filtering = updated_tech_contacts.map { |c| c[:contact_id] }
      current_tech_ids_from_map = current_tech_contacts.map { |c| c[:contact_id] }
      domain.tech_contact_ids = tech_ids_after_filtering if tech_ids_after_filtering.sort != current_tech_ids_from_map.sort

      notify_about_removed_duplicates unless @removed_duplicates.empty?

      true
    end

    def remove_duplicate_contacts(contacts_array, reference_contact, role)
      return contacts_array unless reference_contact && contacts_array.present?

      contacts_array.reject do |contact_hash|
        contact = Contact.find_by(id: contact_hash[:contact_id])
        next false unless contact

        is_duplicate = duplicate_contact?(contact, reference_contact)
        if is_duplicate
          @removed_duplicates << {
            role: role,
            code: contact.code,
            duplicate_of: reference_contact.code
          }
        end
        is_duplicate
      end
    end

    def duplicate_contact?(contact1, contact2)
      return false unless contact1 && contact2

      contact1.code == contact2.code ||
        (contact1.name == contact2.name &&
         contact1.ident == contact2.ident &&
         contact1.email == contact2.email &&
         contact1.phone == contact2.phone)
    end

    def filter_duplicate_contacts_before_assignment(props, role)
      @removed_duplicates ||= []
      registrant = domain.registrant
      
      # Get existing contacts
      existing_admin_contacts = domain.admin_domain_contacts.map(&:contact)
      existing_tech_contacts = domain.tech_domain_contacts.map(&:contact)
      
      # Filter new contacts being added
      filtered_props = props.select do |prop|
        next true if prop[:_destroy] # Keep removal operations
        
        new_contact = Contact.find_by(id: prop[:contact_id])
        next false unless new_contact
        
        # Check against registrant
        if registrant && duplicate_contact?(new_contact, registrant)
          @removed_duplicates << {
            role: role,
            code: new_contact.code,
            duplicate_of: registrant.code
          }
          next false
        end
        
        # Check against existing admin contacts
        is_duplicate = existing_admin_contacts.any? { |existing| duplicate_contact?(new_contact, existing) }
        if is_duplicate && role == 'admin'
          duplicate_of = existing_admin_contacts.find { |existing| duplicate_contact?(new_contact, existing) }
          @removed_duplicates << {
            role: role,
            code: new_contact.code,
            duplicate_of: duplicate_of.code
          }
          next false
        end
        
        # Check against existing tech contacts
        is_duplicate = existing_tech_contacts.any? { |existing| duplicate_contact?(new_contact, existing) }
        if is_duplicate && role == 'tech'
          duplicate_of = existing_tech_contacts.find { |existing| duplicate_contact?(new_contact, existing) }
          @removed_duplicates << {
            role: role,
            code: new_contact.code,
            duplicate_of: duplicate_of.code
          }
          next false
        end
        
        # For tech contacts, also check against admin contacts
        if role == 'tech'
          is_duplicate = existing_admin_contacts.any? { |existing| duplicate_contact?(new_contact, existing) }
          if is_duplicate
            duplicate_of = existing_admin_contacts.find { |existing| duplicate_contact?(new_contact, existing) }
            @removed_duplicates << {
              role: role,
              code: new_contact.code,
              duplicate_of: duplicate_of.code
            }
            next false
          end
        end
        
        true
      end
      
      notify_about_removed_duplicates unless @removed_duplicates.empty?
      filtered_props
    end

    def notify_about_removed_duplicates
      return if @removed_duplicates.empty?

      # Template: Admin contact EE123:DFD39958 was discarded as duplicate
      message = ''
      @removed_duplicates.each do |duplicate|
        message += ". #{duplicate[:role].capitalize} contact #{duplicate[:code]} was discarded as duplicate;"
      end

      domain.skipped_domain_contacts_validation = message
    end

    def validate_domain_integrity
      domain.auth_info = params[:transfer_code] if params[:transfer_code]

      return unless domain.discarded?

      domain.add_epp_error('2304', nil, nil, I18n.t(:object_status_prohibits_operation))
    end

    def assign_new_registrant
      domain.add_epp_error('2306', nil, nil, %i[registrant cannot_be_missing]) unless params[:registrant][:code]

      contact_code = params[:registrant][:code]
      contact = Contact.find_by(code: contact_code)
      validate_email(contact.email) if contact

      regt = Registrant.find_by(code: params[:registrant][:code])
      unless regt
        domain.add_epp_error('2303', 'registrant', params[:registrant], %i[registrant not_found])
        return
      end

      replace_domain_registrant(regt)
    end

    def replace_domain_registrant(new_registrant)
      return if domain.registrant == new_registrant

      @changes_registrant = true unless domain.registrant.identical_to?(new_registrant)
      if @changes_registrant && domain.registrant_change_prohibited?
        domain.add_epp_error(2304, 'status', DomainStatus::SERVER_REGISTRANT_CHANGE_PROHIBITED,
                             I18n.t(:object_status_prohibits_operation))
      else
        domain.registrant = new_registrant
        domain.transfer_code = SecureRandom.hex
      end
    end

    def assign_nameserver_modifications
      @nameservers = []
      params[:nameservers].each do |ns_attr|
        case ns_attr[:action]
        when 'rem'
          validate_ns_integrity(ns_attr)
        when 'add'
          @nameservers << ns_attr.except(:action)
        end
      end

      domain.nameservers_attributes = @nameservers if @nameservers.present?
    end

    def validate_ns_integrity(ns_attr)
      ns = domain.nameservers.from_hash_params(ns_attr.except(:action)).first
      if ns
        @nameservers << { id: ns.id, _destroy: 1 }
      else
        domain.add_epp_error('2303', 'hostAttr', ns_attr[:hostname], %i[nameservers not_found])
      end
    end

    def assign_dnssec_modifications
      @dnskeys = []
      params[:dns_keys].each do |key|
        case key[:action]
        when 'add'
          validate_dnskey_integrity(key)
        when 'rem'
          assign_removable_dnskey(key)
        end
      end

      domain.dnskeys_attributes = @dnskeys.uniq
    end

    def validate_dnskey_integrity(key)
      if key[:public_key] && !Setting.key_data_allowed
        domain.add_epp_error('2306', nil, nil, %i[dnskeys key_data_not_allowed])
      elsif Dnskey.pub_key_base64?(key[:public_key])
        @dnskeys << key.except(:action)
      else
        domain.add_epp_error(2005, nil, nil, %i[dnskeys invalid])
      end
    end

    def assign_removable_dnskey(key)
      dnkey = domain.dnskeys.find_by(key.except(:action))
      domain.add_epp_error(2303, nil, nil, %i[dnskeys not_found]) unless dnkey

      @dnskeys << { id: dnkey.id, _destroy: 1 } if dnkey
    end

    def start_validate_email(props)
      contact = Contact.find_by(code: props[0][:contact_code])

      return if contact.nil?

      validate_email(contact.email)
    end

    def validate_email(email)
      return true if Rails.env.test?
      return true if domain.disputed?

      %i[regex mx].each do |m|
        result = Actions::SimpleMailValidator.run(email: email, level: m)
        next if result

        domain.add_epp_error(
          '2005',
          nil,
          nil,
          "#{I18n.t(:parameter_value_syntax_error)} #{I18n.t(:email_did_not_pass_validation, email: email)}"
        )
        @error = true
        return false
      end

      true
    end

    def assign_admin_contact_changes
      props = gather_domain_contacts(params[:contacts].select { |c| c[:type] == 'admin' })

      start_validate_email(props) if props.present?

      if props.any? && domain.admin_change_prohibited?
        domain.add_epp_error('2304', 'admin', DomainStatus::SERVER_ADMIN_CHANGE_PROHIBITED,
                             I18n.t(:object_status_prohibits_operation))
      elsif props.present?
        # Filter duplicates before assignment
        props = filter_duplicate_contacts_before_assignment(props, 'admin')
        domain.admin_domain_contacts_attributes = props if props.present?
        check_for_same_contacts(props, 'admin') if props.present?
      end
    end

    def assign_tech_contact_changes
      props = gather_domain_contacts(params[:contacts].select { |c| c[:type] == 'tech' },
                                     admin: false)

      start_validate_email(props) if props.present?

      if props.any? && domain.tech_change_prohibited?
        domain.add_epp_error('2304', 'tech', DomainStatus::SERVER_TECH_CHANGE_PROHIBITED,
                             I18n.t(:object_status_prohibits_operation))
      elsif props.present?
        # Filter duplicates before assignment
        props = filter_duplicate_contacts_before_assignment(props, 'tech')
        domain.tech_domain_contacts_attributes = props if props.present?
        check_for_same_contacts(props, 'tech') if props.present?
      end
    end

    def gather_domain_contacts(contacts, admin: true)
      props = []

      contacts.each do |c|
        contact = contact_for_action(action: c[:action], method: admin ? 'admin' : 'tech',
                                     code: c[:code])
        entry = assign_contact(contact, add: c[:action] == 'add', admin: admin, code: c[:code])
        props << entry if entry.is_a?(Hash)
      end

      props
    end

    def contact_for_action(action:, method:, code:)
      contact = Epp::Contact.find_by(code: code)
      return contact if action == 'add' || !contact

      existing_contact(id: contact.id, admin: method == 'admin')
    end

    def existing_contact(id:, admin: true)
      return domain.admin_domain_contacts.find_by(contact_id: id) if admin

      domain.tech_domain_contacts.find_by(contact_id: id)
    end

    def assign_contact(obj, code:, add: false, admin: true)
      if obj.blank?
        domain.add_epp_error('2303', 'contact', code, %i[domain_contacts not_found])
      elsif obj.try(:org?) && admin && add
        domain.add_epp_error('2306', 'contact', code,
                             %i[domain_contacts admin_contact_can_be_only_private_person])
      else
        assigned_contact_hash(obj, add, admin)
      end
    end

    def assigned_contact_hash(obj, add, admin)
      return if !existing_contact(id: obj.id, admin: admin).nil? && add

      add ? { contact_id: obj.id, contact_code: obj.code } : { id: obj.id, _destroy: 1 }
    end

    def assign_requested_statuses
      return unless params[:statuses]

      @rem = []
      @add = []
      @failed = false

      params[:statuses].each { |s| verify_status_eligiblity(s) }
      domain.statuses = (domain.statuses - @rem + @add) unless @failed
    end

    def verify_status_eligiblity(status_entry)
      status, action = status_entry.select_keys(:status, :action)
      return unless permitted_status?(status, action)

      action == 'add' ? @add << status : @rem << status
    end

    def permitted_status?(status, action)
      if DomainStatus::CLIENT_STATUSES.include?(status) &&
         (domain.statuses.include?(status) || action == 'add')
        return true
      end

      domain.add_epp_error('2303', 'status', status, %i[statuses not_found])
      @failed = true
      false
    end

    def ask_registrant_verification
      if verify_registrant_change? && !bypass_verify &&
         Setting.request_confirmation_on_registrant_change_enabled
        domain.registrant_verification_asked!(params, params[:registrar])
      end
    end

    def verify_registrant_change?
      return validate_dispute_case if domain.disputed?
      return false if !@changes_registrant || true?(params[:registrant][:verified])

      true
    end

    def validate_dispute_case
      unless @changes_registrant
        domain.add_epp_error(
          '2304', nil, nil, %i[base dispute_update_requires_registrant_change]
        )
        return false
      end

      dispute = Dispute.active.find_by(domain_name: domain.name, password: params[:reserved_pw])
      if dispute
        @dispute_validated = true
        return false
      end

      if params[:reserved_pw].present?
        domain.add_epp_error('2202', nil, nil, %i[base invalid_auth_information_disputed])
      else
        domain.add_epp_error('2304', nil, nil, %i[base required_parameter_missing_disputed])
      end
      false
    end

    def commit
      return false if any_errors?
      return false unless domain.save

      Dispute.close_by_domain(domain.name) if @dispute_validated
      true
    end

    def any_errors?
      return true if domain.errors[:epp_errors].any? || domain.invalid?

      false
    end

    def true?(obj)
      obj.to_s.downcase == 'true'
    end

    def maybe_validate_phone_number
      OrgRegistrantPhoneCheckerJob.perform_later(type: 'single', registrant_user_code: domain.registrant.code)
    end
  end
end

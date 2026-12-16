class Ability
  include CanCan::Ability

  def initialize(user, ip = nil)
    @ip = ip
    alias_action :show, to: :view
    alias_action :show, :create, :update, :destroy, to: :crud

    @user = user || User.new

    case @user.class.to_s
    when 'AdminUser'
      @user.roles&.each { |role| send(role) }
    when 'ApiUser'
      @user.roles&.each { |role| send(role) }
    when 'RegistrantUser'
      static_registrant
    end

    # Public user
    can :show, :dashboard
    can :create, :registrant_domain_update_confirm
  end

  #
  # User roles
  #

  def super # Registrar/api_user dynamic role
    epp
    billing
    can :manage, ApiUser
    can :verify, ApiUser
    can :manage, WhiteIp
    can :manage, Certificate
  end

  def epp # Registrar/api_user dynamic role
    can :manage, Account

    # Epp::Server
    can :create, Epp::Server

    # Poll
    can :manage, :poll

    # REPP
    can(:manage, :repp)

    # EPP
    can(:create, :epp_login) # billing can establish epp connection in order to login
    # can(:create, :epp_request)

    # Epp::Domain
    can(:info, Epp::Domain)
    can(:check,    Epp::Domain)
    can(:create,   Epp::Domain)
    can(:renew,    Epp::Domain) { |d| d.registrar_id == @user.registrar_id }
    can(:remove_hold, Epp::Domain) { |d| d.registrar_id == @user.registrar_id }
    can(:update,   Epp::Domain) { |d, pw| d.registrar_id == @user.registrar_id || d.transfer_code == pw }
    can(:transfer, Epp::Domain)
    can(:delete,   Epp::Domain) { |d, pw| d.registrar_id == @user.registrar_id || d.transfer_code == pw }

    # Epp::Contact
    can(:info, Epp::Contact) do |c, pw|
      c.registrar_id == @user.registrar_id ||
        pw.blank? ? true : c.auth_info == pw ||
          c.transferred_passwords.include?(pw)
    end
    can(:view_full_info, Epp::Contact) do |c, pw|
      c.registrar_id == @user.registrar_id || c.auth_info == pw || c.transferred_passwords.include?(pw)
    end
    can(:check,  Epp::Contact)
    can(:create, Epp::Contact)
    can(:update, Epp::Contact) { |c, pw| c.registrar_id == @user.registrar_id || c.auth_info == pw }
    can(:delete, Epp::Contact) { |c, pw| c.registrar_id == @user.registrar_id || c.auth_info == pw }
    can(:renew,  Epp::Contact)
    can(:transfer, Epp::Contact)
    can(:verify, Epp::Contact)
    can(:view_password, Epp::Contact) { |c, pw| c.registrar_id == @user.registrar_id || c.auth_info == pw }
  end

  def billing # Registrar/api_user dynamic role
    can(:manage, Invoice) { |i| i.buyer_id == @user.registrar_id }
    can :manage, Account
    can :manage, :deposit
    can :read, AccountActivity
    can :manage, :balance_auto_reload
  end

  def customer_service # Admin/admin_user dynamic role
    user
    can :manage, Domain
    can :manage, Contact
    can :manage, Registrar
  end

  def admin # Admin/admin_user dynamic role
    customer_service
    can :manage, Setting
    can :manage, BlockedDomain
    can :manage, ReservedDomain
    can :read, ReservedDomain::Lifecycle
    can :read, ReserveDomainInvoice
    can :download, ReserveDomainInvoice
    can :manage, DNS::Zone
    can :manage, Version::DomainVersion
    can :manage, Version::ContactVersion
    can :read, Version::ReservedDomainVersion
    can :manage, Billing::Price
    can :manage, User
    can :manage, ApiUser
    can :manage, AdminUser
    can :manage, Auction
    can :manage, Certificate
    can :manage, LegalDocument
    can :manage, BankStatement
    can :manage, BankTransaction
    can :manage, Invoice
    can :manage, WhiteIp
    can :manage, Account
    can :manage, AccountActivity
    can :manage, Dispute
    can :read, ApiLog::EppLog
    can :read, ApiLog::ReppLog
    can :update, :pending
    can :destroy, :pending
    can :create, :zonefile
    can :access, :settings_menu
    can :manage, :mass_actions
    can :manage, BouncedMailAddress
    can :read, BouncedMailAddress::Log
    can :manage, Report
  end

  def static_registrant
    customer_service
    can :manage, :registrant_domains
    can :manage, :registrant_whois
    can :manage, Domain
  end

  def user
    can :show, :dashboard
  end
end

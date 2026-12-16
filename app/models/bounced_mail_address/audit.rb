# Who changes the bounce list in the current request, job or task;
# BouncedMailAddress::Log records it.
class BouncedMailAddress::Audit < ActiveSupport::CurrentAttributes
  attribute :actor
end

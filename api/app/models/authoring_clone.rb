# Durable retry receipt. It deliberately has no polymorphic association: deleting
# a draft must not allow a delayed retry to create a second copy.
class AuthoringClone < ApplicationRecord
  attr_readonly :school_id

  belongs_to :user
end

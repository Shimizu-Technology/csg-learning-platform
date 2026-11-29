# Give bookings made during the demo an immediate, synthetic join link.
# This is loaded only by the guarded, local demo server.
PrivateMeetingBooking.before_validation(on: :create) do
  self.zoom_url ||= "https://example.invalid/seedling-meeting"
end

module MeetingLinks
  JOIN_URL = %r{
    \b(?:
      (?:[a-z0-9-]+\.)*(?:zoom\.(?:us|com)|zoomgov\.com)/(?:j|my|wc|s)/ |
      meet\.google\.com/ | teams\.(?:microsoft\.com|live\.com)/ |
      (?:[a-z0-9-]+\.)*webex\.com/(?:meet\b|join/) | whereby\.com/
    )
  }ix
end

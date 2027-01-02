module CodeWorkspace
  module Release
    # Compatibility release. The writer sets [1]; Wave 2's compatibility keeps [1]; its writer sets [1, 2].
    ORIGINATING_WAVES = [].freeze

    def self.originates?(language)
      ORIGINATING_WAVES.include?(CodeWorkspace.wave_of(language))
    end
  end
end

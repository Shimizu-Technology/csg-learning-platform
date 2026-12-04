require "json_schemer"

# Validate documented responses and explicitly checked request bodies.
module OpenapiContract
  DOCUMENT = JSON.parse(Rails.root.join("../docs/openapi.json").read)
  SCHEMER = JSONSchemer.schema(DOCUMENT)
  HTTP_METHODS = %w[get put post delete options head patch trace].freeze
  OPERATIONS = DOCUMENT.fetch("paths").flat_map do |path, methods|
    pattern = Regexp.new("\\A#{path.gsub(/\{[^}]+\}/, '[^/]+')}\\z")
    methods.slice(*HTTP_METHODS).map { |method, operation| [ method, pattern, operation ] }
  end.freeze

  ERROR_COVERED = Set.new
  COVERED = Set.new
  EXERCISED_SCHEMAS = Set.new
  # Request-only schemas without an explicit request check are exempt.
  SCHEMA_COVERAGE_EXCEPTIONS = %w[ProgressUpdateInput VideoProgressInput WatchProgressInput LessonBlockEditorInput LessonBlockInput AnnouncementCreateRequest LearningPlanUpdateRequest EditorPreferencesInput PersonalPaceUpdateRequest LearnerExtensionUpdateInput NudgePreferenceUpdateRequest CreateRecordingInput UpdateRecordingInput CohortSettingsInput CertificateNameRequest CertificateReasonRequest ExerciseCheckPolicyInput SubmissionGradeInput BatchGradeInput CohortFileCreateInput CohortFileUploadInput CohortLinkCreateInput CohortFileUpdateInput CohortFileVersionCreateInput CohortFolderRenameInput CohortDocCreateInput CohortDocUpdateInput CohortDocRestoreInput CohortFileReviewInput CohortFileCommentCreateInput CohortFileCohortCopyInput CurriculumFileUploadInput CurriculumLinkCreateInput CurriculumDocCreateInput CurriculumFileUpdateInput SchoolBrandUpdateRequest CohortEmailSettingsUpdate CalendarSubscriptionGeneration CohortEmailTemplateInput CohortEmailTemplateCreateRequest CohortEmailConfigurationUpdate].freeze

  def self.observe(value, pointer)
    return if value.nil?

    schema = pointer.delete_prefix("#/").split("/").reduce(DOCUMENT) { |node, key| node.is_a?(Array) ? node.fetch(key.to_i) : node.fetch(key) }
    if schema["$ref"]
      ref = schema.fetch("$ref")
      EXERCISED_SCHEMAS.add(ref.delete_prefix("#/components/schemas/"))
      observe(value, ref)
    end
    %w[anyOf oneOf allOf].each do |keyword|
      schema.fetch(keyword, []).each_index do |index|
        branch = "#{pointer}/#{keyword}/#{index}"
        observe(value, branch) if SCHEMER.ref(branch).valid?(value)
      end
    end
    if value.is_a?(Hash)
      properties = schema.fetch("properties", {})
      value.each do |key, item|
        if properties.key?(key)
          observe(item, "#{pointer}/properties/#{key}")
        elsif schema["additionalProperties"].is_a?(Hash)
          observe(item, "#{pointer}/additionalProperties")
        end
      end
    elsif value.is_a?(Array) && schema["items"]
      value.each { |item| observe(item, "#{pointer}/items") }
    end
  end

  def self.validate_response!(operation, status, body, label:)
    definition = operation.fetch("responses")[status.to_s]
    raise Minitest::Assertion, "Undocumented success status #{status} for #{label}" unless definition

    schema = definition.dig("content", "application/json", "schema")
    return unless schema # Only explicitly documented bodyless responses skip validation.

    validate_schema!(schema, body, label:)
  end

  def self.validate_request!(request)
    label = "#{request.request_method} #{request.path} request body"
    schema = operation_for(request)&.last&.dig("requestBody", "content", request.media_type, "schema")
    raise Minitest::Assertion, "Undocumented OpenAPI #{label}" unless schema

    validate_schema!(schema, JSON.parse(request.raw_post), label:)
  end

  def self.operation_for(request)
    OPERATIONS.find { |verb, pattern, _| verb == request.request_method.downcase && pattern.match?(request.path) }
  end

  def self.validate_schema!(schema, body, label:)
    ref = schema.fetch("$ref")
    errors = SCHEMER.ref(ref).validate(body).to_a
    raise Minitest::Assertion, "OpenAPI #{label}: #{errors.map { |error| error.slice('data_pointer', 'type', 'details') }.inspect}" unless errors.empty?

    EXERCISED_SCHEMAS.add(ref.delete_prefix("#/components/schemas/"))
    observe(body, ref)
  end

  def process(method, path, **options)
    result = super
    contract = OpenapiContract.operation_for(request)
    # Successes must be documented; an error status an operation documents
    # itself (for example 409 on the curriculum copy) is validated against
    # that operation's schema rather than the shared error responses.
    own_error = contract && !response.successful? && contract.last.fetch("responses").key?(response.status.to_s)
    if contract && (response.successful? || own_error)
      OpenapiContract.validate_response!(contract.last, response.status, response.body.present? ? response.parsed_body : nil, label: "#{method} #{request.path}")
      COVERED.add([ contract.first, contract[1].source, response.status.to_s ])
    end
    shared = DOCUMENT.fetch("x-shared-error-responses")[response.status.to_s]
    if !own_error && request.path.start_with?("/api/v1/") && shared && response.media_type == "application/json"
      definition = DOCUMENT.fetch("components").fetch("responses").fetch(response.status.to_s)
      OpenapiContract.validate_response!({ "responses" => { response.status.to_s => definition } }, response.status, response.parsed_body, label: "#{method} #{request.path} error")
      ERROR_COVERED.add(response.status.to_s)
    end
    result
  end
end

ActionDispatch::Integration::Session.prepend(OpenapiContract)

# Run serially when checking the whole inventory so observations stay in-process.
if ENV["OPENAPI_COVERAGE"] == "1"
  Minitest.after_run do
    path = ENV["OPENAPI_COVERAGE_PATH"]
    operations = OpenapiContract::OPERATIONS
    if path
      operations = operations.select { |_, pattern, _| pattern.match?(path) }
      abort "Unknown OpenAPI coverage path: #{path}" if operations.empty?
    end
    expected = operations.flat_map do |verb, pattern, operation|
      operation.fetch("responses").keys.map { |status| [ verb, pattern.source, status ] }
    end
    missing = expected - OpenapiContract::COVERED.to_a
    if path
      abort "Untested OpenAPI responses: #{missing.inspect}" unless missing.empty?
      next
    end
    unexercised = OpenapiContract::DOCUMENT.fetch("components").fetch("schemas").keys -
      OpenapiContract::EXERCISED_SCHEMAS.to_a - OpenapiContract::SCHEMA_COVERAGE_EXCEPTIONS
    missing_errors = OpenapiContract::DOCUMENT.fetch("x-shared-error-responses").keys - OpenapiContract::ERROR_COVERED.to_a
    abort "Untested shared errors: #{missing_errors.inspect}; Untested OpenAPI responses: #{missing.inspect}; unexercised schemas: #{unexercised.inspect}" unless missing.empty? && unexercised.empty? && missing_errors.empty?
  end
end

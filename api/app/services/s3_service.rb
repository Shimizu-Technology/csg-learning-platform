class S3Service
  MAX_UPLOAD_SIZE = 5.gigabytes
  PRESIGN_EXPIRY = 3600 # 1 hour
  VIDEO_STREAM_EXPIRY = 2.hours.to_i
  MULTIPART_PRESIGN_EXPIRY = 24.hours.to_i

  class << self
    def configured?
      bucket_name.present? &&
        ENV["AWS_ACCESS_KEY_ID"].present? &&
        ENV["AWS_SECRET_ACCESS_KEY"].present?
    end

    def generate_presigned_post(key, content_type, max_size: MAX_UPLOAD_SIZE)
      bucket = s3_resource.bucket(bucket_name)

      bucket.presigned_post(
        key: key,
        content_type: content_type,
        success_action_status: "201",
        expires: Time.current + PRESIGN_EXPIRY
      ).tap do |post|
        post.content_length_range(1..max_size)
      end
    end

    # Pass response_content_type to pin the type storage serves, for inline previews.
    def generate_presigned_url(key, expires_in: PRESIGN_EXPIRY, response_content_disposition: nil, response_content_type: nil)
      presigner = Aws::S3::Presigner.new(client: s3_client)
      options = { bucket: bucket_name, key: key, expires_in: expires_in }
      options[:response_content_disposition] = response_content_disposition if response_content_disposition
      options[:response_content_type] = response_content_type if response_content_type
      presigner.presigned_url(:get_object, **options)
    end

    def put_learner_work_archive(key, io, fingerprint:)
      io.rewind
      s3_client.put_object(bucket: bucket_name, key: key, body: io, content_type: "application/zip",
        cache_control: "private, no-store", metadata: { "enrollments" => fingerprint })
    end

    def prune_learner_work_archives(prefix:, before:)
      # Keys start with a fixed-width creation timestamp, so the first page
      # contains the oldest uploads (including any job that died before notice).
      objects = s3_client.list_objects_v2(bucket: bucket_name, prefix: prefix, max_keys: 250).contents
      expired = objects.take_while { |object| object.key < before }
      return if expired.empty?

      result = s3_client.delete_objects(bucket: bucket_name, delete: { objects: expired.map { |object| { key: object.key } }, quiet: true })
      raise "Could not prune learner work archives" if result.errors.any?
    end

    def create_multipart_upload(key, content_type, metadata: nil)
      options = { bucket: bucket_name, key: key, content_type: content_type }
      options[:metadata] = metadata if metadata
      s3_client.create_multipart_upload(**options).upload_id
    end

    def generate_presigned_upload_part_url(key, upload_id, part_number, expires_in: MULTIPART_PRESIGN_EXPIRY)
      presigner = Aws::S3::Presigner.new(client: s3_client)
      presigner.presigned_url(
        :upload_part,
        bucket: bucket_name,
        key: key,
        upload_id: upload_id,
        part_number: part_number,
        expires_in: expires_in
      )
    end

    def complete_multipart_upload(key, upload_id, parts)
      s3_client.complete_multipart_upload(
        bucket: bucket_name,
        key: key,
        upload_id: upload_id,
        multipart_upload: {
          parts: parts
            .sort_by { |part| part.fetch(:part_number).to_i }
            .map { |part| { part_number: part.fetch(:part_number).to_i, etag: part.fetch(:etag).to_s } }
        }
      )
      true
    end

    def abort_multipart_upload(key, upload_id)
      s3_client.abort_multipart_upload(
        bucket: bucket_name,
        key: key,
        upload_id: upload_id
      )
      true
    rescue Aws::S3::Errors::NoSuchUpload
      true
    rescue Aws::S3::Errors::ServiceError => e
      Rails.logger.error("[S3Service] multipart abort error: #{e.message}")
      false
    end

    def delete_object(key)
      s3_resource.bucket(bucket_name).object(key).delete
      true
    rescue Aws::S3::Errors::NoSuchKey
      true
    rescue Aws::S3::Errors::ServiceError => e
      Rails.logger.error("[S3Service] delete error: #{e.message}")
      false
    end

    def object_exists?(key)
      s3_client.head_object(bucket: bucket_name, key: key)
      true
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      false
    end

    def object_metadata(key)
      resp = s3_client.head_object(bucket: bucket_name, key: key)
      {
        content_type: resp.content_type,
        content_length: resp.content_length,
        etag: resp.etag,
        metadata: resp.metadata,
        last_modified: resp.last_modified
      }
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      nil
    end

    # The first bytes of an object, for checking an upload is the format it
    # claims to be. Nil when the object is missing.
    # Pass the HEAD etag as `if_match` so the bytes checked are the object
    # about to be copied; a changed object raises PreconditionFailed.
    def read_prefix(key, bytes: 512, if_match: nil)
      options = { bucket: bucket_name, key: key, range: "bytes=0-#{bytes - 1}" }
      options[:if_match] = if_match if if_match
      s3_client.get_object(**options).body.read
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      nil
    end

    def stream_range(key, first, last, &block)
      s3_client.get_object(bucket: bucket_name, key: key, range: "bytes=#{first}-#{last}", &block)
    end

    # Streams an object to the block in chunks, for building an archive
    # without holding it in memory. Raising from the block stops the
    # download. False when the object is missing.
    def stream_object(key, &block)
      s3_client.get_object(bucket: bucket_name, key: key, &block)
      true
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey
      false
    end

    # Pass the staging object's etag when publishing an upload, so a racing
    # re-upload cannot be published. Copies of already-published objects omit it.
    def copy_object(source_key, destination_key, etag: nil)
      options = { bucket: bucket_name, key: destination_key, copy_source: "#{bucket_name}/#{source_key}" }
      options[:copy_source_if_match] = etag if etag
      s3_client.copy_object(**options)
    end

    def s3_client
      # Use the same accessor style as `configured?` so a missing env var causes
      # `configured?` to return false rather than `s3_client` raising KeyError.
      # Memoization is intentional, but only kicks in once credentials are
      # actually present.
      @s3_client ||= Aws::S3::Client.new(
        region: region,
        access_key_id: ENV["AWS_ACCESS_KEY_ID"],
        secret_access_key: ENV["AWS_SECRET_ACCESS_KEY"]
      )
    end

    private

    def bucket_name
      ENV.fetch("AWS_S3_BUCKET", "")
    end

    def region
      ENV.fetch("AWS_REGION", "us-east-1")
    end

    def s3_resource
      @s3_resource ||= Aws::S3::Resource.new(client: s3_client)
    end
  end
end

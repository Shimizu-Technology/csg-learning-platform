class CreateRecordingSharesAndPlays < ActiveRecord::Migration[8.1]
  def change
    create_table :recording_shares do |t|
      t.bigint :school_id, null: false
      t.bigint :recording_id, null: false, index: { unique: true }
      t.uuid :revision, null: false
      t.string :token_digest, index: { unique: true }
      t.text :encrypted_token
      t.timestamps
      t.check_constraint "(token_digest IS NULL) = (encrypted_token IS NULL)", name: "recording_share_token_pair"
    end

    create_table :recording_plays do |t|
      t.bigint :school_id, null: false
      t.bigint :recording_id, null: false
      t.uuid :play_id, null: false
      t.boolean :public_link, null: false
      t.bigint :user_id
      t.datetime :created_at, null: false
      t.index [ :recording_id, :play_id ], unique: true
      t.index [ :school_id, :user_id ]
      t.check_constraint "NOT public_link OR user_id IS NULL", name: "anonymous_public_plays"
    end

    %i[recording_shares recording_plays].each do |table|
      add_foreign_key table, :recordings, column: [ :school_id, :recording_id ],
        primary_key: [ :school_id, :id ], on_delete: :cascade
    end
    add_foreign_key :recording_plays, :school_memberships, column: [ :school_id, :user_id ],
      primary_key: [ :school_id, :user_id ]
  end
end

module Api
  module V1
    class MessagesSearchController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/messages/search?q=hello
      def index
        query = params[:q].to_s.strip
        if query.length < 2
          render json: { results: [] }
          return
        end

        channel_ids = Channel.visible_for(current_user, context: current_school_context).pluck(:id)
        direct_ids = DirectConversation.visible_for(current_user, context: current_school_context).pluck(:id)
        if channel_ids.empty? && direct_ids.empty?
          render json: { results: [] }
          return
        end
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query.downcase)}%"

        base = SchoolContext.enabled? ? current_school_context.scope(Message) : Message
        messages = base.visible
          .includes(:author, :channel, { direct_conversation: :users }, :message_attachments, :replies, :source, { message_reactions: :user })
          .where("LOWER(body) LIKE ?", pattern)
          .where(Message.arel_table[:channel_id].in(channel_ids).or(Message.arel_table[:direct_conversation_id].in(direct_ids)))
          .order(created_at: :desc, id: :desc)
          .limit(search_limit)

        messages = messages.to_a
        sources = MessageSource.preload(messages, viewer: current_user, context: current_school_context)
        render json: {
          results: messages.map { |message| result_json(message, sources) }
        }
      end

      private

      def search_limit
        params.fetch(:limit, 30).to_i.clamp(1, 50)
      end

      def result_json(message, sources)
        json = MessageJson.render(message, current_user: current_user, stream_url: false, sources: sources)
        json[:context] = if message.channel
          {
            type: "channel",
            id: message.channel_id,
            label: "##{message.channel.name}",
            workspace_id: message.channel.workspace_id,
            cohort_id: message.channel.cohort_id
          }
        else
          {
            type: "direct_conversation",
            id: message.direct_conversation_id,
            label: message.direct_conversation.title_for(current_user),
            workspace_id: message.direct_conversation.workspace_id,
            cohort_id: message.direct_conversation.cohort_id
          }
        end
        json
      end
    end
  end
end

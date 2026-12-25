# frozen_string_literal: true

module Agents
  module Supporters
    # CYRA-1197 — a plan or a stop the machine cannot judge (its session fails, its answer is unreadable) posts
    # no verdict, so the server would offer it again every round while everything behind it waited. After a
    # few offers without a verdict the item rests for a while and the next one is served; it comes back later.
    module OfferLimit
      MAX_OFFERS = 3
      WINDOW = 1.hour
      # CYRA-1386 — the machine an item was offered to keeps it this long: the others skip it meanwhile, so one
      # plan or stop is judged by one machine, not by every machine at once on the same shared quota.
      RESERVATION = 30.minutes

      module_function

      def resting?(host, digest)
        Rails.cache.read(key(host, digest)).to_i >= MAX_OFFERS || reserved_by_another?(host, digest)
      end

      def offered!(host, digest)
        # CYRA-1456 — a machine that asks again posted no verdict: its session failed, so the item goes back to all.
        if Rails.cache.increment(key(host, digest), 1, expires_in: WINDOW).to_i > 1
          Rails.cache.delete(reservation_key(digest))
        else
          Rails.cache.write(reservation_key(digest), host.id, expires_in: RESERVATION)
        end
      end

      def reserved_by_another?(host, digest)
        owner = Rails.cache.read(reservation_key(digest))
        owner.present? && owner != host.id
      end

      def key(host, digest) = "agents:supporter:offers:#{host.id}:#{digest}"
      def reservation_key(digest) = "agents:supporter:reserved:#{digest}"
    end
  end
end

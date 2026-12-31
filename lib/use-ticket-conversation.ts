"use client"

import { useCallback, useEffect, useRef, useState } from "react"

type Conversation<T> = {
  ticketId: string; items: T[]; loading: boolean; error: string
}

// Only display responses for the selected ticket. An older request can never
// overwrite a newer conversation, even if the network responds out of order.
export function useTicketConversation<T>(
  ticketId: string,
  fetchMessages: (id: string) => Promise<{ items: T[]; error: string }>,
) {
  const [state, setState] = useState<Conversation<T>>({ ticketId: "", items: [], loading: false, error: "" })
  const requestVersion = useRef(0)
  const reload = useCallback(async () => {
    const version = ++requestVersion.current
    if (!ticketId) return
    setState({ ticketId, items: [], loading: true, error: "" })
    try {
      const result = await fetchMessages(ticketId)
      if (version === requestVersion.current) setState({ ticketId, items: result.error ? [] : result.items, loading: false, error: result.error })
    } catch {
      if (version === requestVersion.current) setState({ ticketId, items: [], loading: false, error: "Could not load this conversation. Try refreshing." })
    }
  }, [ticketId, fetchMessages])

  useEffect(() => {
    void reload()
    return () => { requestVersion.current += 1 }
  }, [reload])

  const matches = state.ticketId === ticketId
  return {
    messages: matches ? state.items : [],
    loadingMessages: Boolean(ticketId) && (!matches || state.loading),
    messageError: matches ? state.error : "",
    reload,
  }
}

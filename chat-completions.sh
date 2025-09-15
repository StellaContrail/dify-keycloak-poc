API_KEY=app-P0Yu7WJ3kNmScF7ztKmC8mMd

curl -X POST 'http://localhost/api/v1/chat-messages' \
--header "Authorization: Bearer ${API_KEY}" \
--header 'Content-Type: application/json' \
--data-raw '{
  "inputs": {},
  "query": "What are the specs of the iPhone 13 Pro Max?",
  "response_mode": "streaming",
  "conversation_id": "",
  "user": "abc-123"
}' \
--verbose

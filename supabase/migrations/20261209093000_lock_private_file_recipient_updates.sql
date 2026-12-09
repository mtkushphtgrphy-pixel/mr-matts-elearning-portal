-- Students may only set the viewed timestamp on their own assignment rows.
revoke update on public.private_file_recipients from authenticated;
grant update (viewed_at) on public.private_file_recipients to authenticated;

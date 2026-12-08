-- a button in "actions on selection" that renders the thumbnails of the selected
-- images into the disk cache, in every size up to the one of the full preview
local dt = require "darktable"

dt.gui.libs.image.register_action("generate-cache", "generate thumbnails", function(_, images)
  local job = dt.gui.create_job("generating thumbnails", true, function(job) job.valid = false end)
  for i, img in ipairs(images) do
    img:generate_cache(true, 0, 7)
    -- lets the cancel callback, and the callbacks of the other scripts, run
    dt.control.sleep(10)
    if not job.valid then return end
    job.percent = i / #images
  end
  job.valid = false
end, "render the thumbnails of the selected images into the disk cache")

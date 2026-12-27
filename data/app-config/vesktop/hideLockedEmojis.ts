import definePlugin from "@utils/types";

export default definePlugin({
    name: "HideLockedEmojis",
    description: "Hide unavailable emojis and empty sections in the emoji picker.",
    authors: [],
    patches: [
        {
            find: ".isEmojiCategoryNitroLocked(",
            replacement: {
                // Discord partitions each section into enabled and disabled emoji.
                // Use the enabled list for both the descriptor count and the grid,
                // before computing row heights, keyboard positions and previews.
                match: /(\.partition\((\i),[^;]{1,180}\.isEmojiDisabled\([^;]{1,180};return [^;]{1,80}\}\)),(\i)=(\i)\.concat\(\i\),/,
                replace: "$1;if(!$4.length)return;$2=$4;let $3=$4,"
            }
        }
    ]
});

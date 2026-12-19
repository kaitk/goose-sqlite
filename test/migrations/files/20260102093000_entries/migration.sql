CREATE TABLE `entry` (
	`id` integer PRIMARY KEY,
	`project_id` integer NOT NULL REFERENCES `project`(`id`) ON DELETE CASCADE,
	`minutes` integer NOT NULL
) STRICT;
--> statement-breakpoint
CREATE INDEX `entry_project_idx` ON `entry` (`project_id`);--> statement-breakpoint
INSERT INTO `project` (`name`) VALUES ('first');

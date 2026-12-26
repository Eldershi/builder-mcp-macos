use super::{
    MAX_BLOCKS, MAX_LITEMATIC_VOLUME, PlacedBlock, SceneBlockState, add_block, nbt_list, read_java_nbt,
};
use nucleation::{BlockState, nbt::{NbtMap, NbtValue}};
use std::collections::HashMap;

const INVALID: &str = "文件不是有效的 WorldEdit / Sponge 蓝图。";

fn vector(value: &NbtValue) -> Result<[i32; 3], String> {
    value.as_int_array()
        .and_then(|v| v.as_slice().try_into().ok())
        .ok_or_else(|| "蓝图的偏移或方块实体坐标无效。".into())
}

fn palette_index(bytes: &mut &[i8]) -> Result<u32, String> {
    let mut result = 0;
    for shift in (0..=28).step_by(7) {
        let (&byte, rest) = bytes.split_first().ok_or("蓝图的方块索引不完整。")?;
        *bytes = rest;
        let byte = byte as u8;
        if shift == 28 && byte > 7 {
            break;
        }
        result |= u32::from(byte & 127) << shift;
        if byte < 128 {
            return Ok(result);
        }
    }
    Err("蓝图的方块索引溢出。".into())
}

// Keep Sponge's placement offset and stream indices into the sparse editor scene.
// PaletteMax is metadata, never an allocation size.
pub(super) fn decode(
    data: &[u8],
    blocks: &mut HashMap<[i32; 3], PlacedBlock>,
) -> Result<(Option<String>, Option<i32>), String> {
    let root = read_java_nbt(data)?;
    let tag = root.get("Schematic").and_then(NbtValue::as_compound).unwrap_or(&root);
    let (container, data_key, v3) = match tag.get("Version").and_then(NbtValue::as_i32) {
        Some(2) => (tag, "BlockData", false),
        Some(3) => (tag.get("Blocks").and_then(NbtValue::as_compound).ok_or(INVALID)?, "Data", true),
        _ => return Err("支持 Sponge v2 和 v3 格式的 .schem 文件。".into()),
    };
    let dimension = |key| match tag.get(key) {
        Some(NbtValue::Short(n)) if *n != 0 => Ok(i32::from(*n as u16)),
        _ => Err(INVALID),
    };
    let size = [dimension("Width")?, dimension("Height")?, dimension("Length")?];
    let volume = size.into_iter().map(i64::from).product::<i64>();
    if volume > MAX_LITEMATIC_VOLUME as i64 {
        return Err("蓝图的包围盒超过 1600 万格。".into());
    }
    let metadata = tag.get("Metadata").and_then(NbtValue::as_compound);
    let name = metadata.and_then(|m| m.get("Name")).and_then(NbtValue::as_string).cloned();
    let data_version = tag.get("DataVersion").and_then(NbtValue::as_i32).ok_or(INVALID)?;
    let mut offset = tag.get("Offset").map(vector).transpose()?.unwrap_or([0; 3]);
    if !v3 && let Some(meta) = metadata {
        // WorldEdit v2 stores absolute minima in Offset and relative placement in WEOffset*.
        let relative = ["WEOffsetX","WEOffsetY","WEOffsetZ"].map(|k| meta.get(k).and_then(NbtValue::as_i32));
        if let [Some(x), Some(y), Some(z)] = relative {
            offset = [x, y, z];
        }
    }
    let mut palette = HashMap::new();
    let entries = container.get("Palette").and_then(NbtValue::as_compound).ok_or(INVALID)?;
    for (key, value) in entries.iter() {
        let index = value.as_i32().filter(|&n| n >= 0).ok_or(INVALID)? as u32;
        let state = SceneBlockState::from_nucleation(BlockState::from_block_string(key)?)?;
        if palette.insert(index, state).is_some() {
            return Err("蓝图的调色板包含重复索引。".into());
        }
    }
    let mut entities = HashMap::<_, &NbtMap>::new();
    if let Some(list) = container.get("BlockEntities") {
        let entries = nbt_list(list).ok_or(INVALID)?;
        if entries.len() > MAX_BLOCKS {
            return Err("蓝图的方块实体数量超过编辑器上限。".into());
        }
        for value in entries {
            let entity = value.as_compound().ok_or(INVALID)?;
            let local = vector(entity.get("Pos").ok_or(INVALID)?)?;
            if !local.into_iter().zip(size).all(|(n, limit)| (0..limit).contains(&n)) {
                return Err("蓝图的方块实体位置超出范围。".into());
            }
            if v3 {
                if let Some(payload) = entity.get("Data") {
                    entities.insert(local, payload.as_compound().ok_or(INVALID)?);
                }
            } else {
                entities.insert(local, entity);
            }
        }
    }
    let Some(NbtValue::ByteArray(raw)) = container.get(data_key) else { return Err(INVALID.into()) };
    let mut bytes = raw.as_slice();
    let [width, _, depth] = size;
    for index in 0..volume as i32 {
        let state = palette.get(&palette_index(&mut bytes)?).ok_or("蓝图引用了未知的调色板索引。")?;
        if state.is_air() { continue; }
        let local = [index % width, index / (width * depth), (index / width) % depth];
        let mut pos = offset;
        for axis in 0..3 {
            pos[axis] = pos[axis].checked_add(local[axis]).ok_or("蓝图的坐标溢出。")?;
        }
        add_block(blocks, pos, state, entities.get(&local).copied())?;
    }
    if !bytes.is_empty() {
        return Err("蓝图中的方块数据超过声明的体积。".into());
    }
    Ok((name, Some(data_version)))
}

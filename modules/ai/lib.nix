{ lib }:
{
  labelModels = label: models: map (model: model // {
    id = "${label}/${model.id}";
    name = "${label} · ${model.name or model.id}";
  }) models;
}

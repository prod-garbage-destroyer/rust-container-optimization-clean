use actix_web::{get, post, web, App, HttpResponse, HttpServer, Responder};
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use uuid::Uuid;

#[cfg(feature = "jemalloc")]
#[global_allocator]
static ALLOC: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

#[derive(Serialize, Deserialize, Clone)]
struct Item {
    id: String,
    name: String,
    price: f64,
}

#[derive(Deserialize)]
struct CreateItemRequest {
    name: String,
    price: f64,
}

struct AppState {
    items: Mutex<Vec<Item>>,
}

#[get("/")]
async fn health() -> impl Responder {
    HttpResponse::Ok().json(serde_json::json!({"status": "ok"}))
}

#[post("/items")]
async fn create_item(
    data: web::Data<AppState>,
    body: web::Json<CreateItemRequest>,
) -> impl Responder {
    let item = Item {
        id: Uuid::new_v4().to_string(),
        name: body.name.clone(),
        price: body.price,
    };
    data.items.lock().unwrap().push(item.clone());
    HttpResponse::Created().json(item)
}

#[get("/items")]
async fn list_items(data: web::Data<AppState>) -> impl Responder {
    let items = data.items.lock().unwrap();
    HttpResponse::Ok().json(serde_json::json!({
        "items": items.clone(),
        "count": items.len()
    }))
}

#[get("/items/{id}")]
async fn get_item(data: web::Data<AppState>, path: web::Path<String>) -> impl Responder {
    let id = path.into_inner();
    let items = data.items.lock().unwrap();
    match items.iter().find(|item| item.id == id) {
        Some(item) => HttpResponse::Ok().json(item),
        None => HttpResponse::NotFound().json(serde_json::json!({"error": "not found"})),
    }
}

#[actix_web::main]
async fn main() -> std::io::Result<()> {
    let data = web::Data::new(AppState {
        items: Mutex::new(Vec::new()),
    });

    HttpServer::new(move || {
        App::new()
            .app_data(data.clone())
            .service(health)
            .service(create_item)
            .service(list_items)
            .service(get_item)
    })
    .bind("0.0.0.0:8080")?
    .run()
    .await
}
